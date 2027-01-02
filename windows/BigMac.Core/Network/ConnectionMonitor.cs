using System.Diagnostics;
using System.Net;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text.RegularExpressions;
using BigMac.Core.Models;

namespace BigMac.Core.Network;

/// <summary>
/// Captures active TCP/UDP connections on Windows via `netstat -ano` + process lookup + risk scoring
/// (binary location, Authenticode signer, listening on all interfaces, risky remote ports, LOLBins),
/// and provides guarded process isolation (NtSuspendProcess / NtResumeProcess) and termination (Process.Kill).
/// </summary>
public sealed partial class ConnectionMonitor
{
    private const uint PROCESS_SUSPEND_RESUME = 0x0800;

    private static readonly HashSet<int> HighRiskPorts = [4444, 4445, 1337, 31337, 5555, 6667, 6697, 8443, 9001, 9050];

    private static readonly HashSet<string> LolBinNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "powershell", "pwsh", "cmd", "mshta", "rundll32", "regsvr32", "certutil",
        "bitsadmin", "wscript", "cscript", "curl", "msiexec", "installutil"
    };

    private static readonly HashSet<string> ProtectedProcessNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "system", "idle", "system idle", "smss", "csrss", "wininit", "services",
        "lsass", "svchost", "winlogon", "dwm", "explorer", "registry",
        "memory compression", "fontdrvhost", "sihost", "runtimebroker",
        "securityhealthservice", "msmpeng", "bigmac"
    };

    [DllImport("kernel32.dll", SetLastError = true)]
    [SupportedOSPlatform("windows")]
    private static extern IntPtr OpenProcess(uint desiredAccess, bool inheritHandle, int processId);

    [DllImport("kernel32.dll", SetLastError = true)]
    [SupportedOSPlatform("windows")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("ntdll.dll")]
    [SupportedOSPlatform("windows")]
    private static extern int NtSuspendProcess(IntPtr processHandle);

    [DllImport("ntdll.dll")]
    [SupportedOSPlatform("windows")]
    private static extern int NtResumeProcess(IntPtr processHandle);

    [GeneratedRegex(@"^\s*(TCP|UDP)\s+(\S+)\s+(\S+)\s+(\S+)?\s*(\d+)\s*$", RegexOptions.CultureInvariant)]
    private static partial Regex NetstatLineRegex();

    public async Task<IReadOnlyList<ConnectionEntry>> SnapshotAsync(CancellationToken ct = default)
    {
        return await Task.Run(() =>
        {
            if (!OperatingSystem.IsWindows())
                return (IReadOnlyList<ConnectionEntry>)[];

            var output = RunCommand("netstat.exe", "-ano");
            var pidInfo = SnapshotProcessInfo();
            return ParseNetstatOutput(output, pidInfo);
        }, ct);
    }

    // MARK: - Guarded Process Isolation (NtSuspendProcess / NtResumeProcess) & Termination

    /// <summary>
    /// Enforces hard guardrails against suspending or terminating protected OS PIDs, self PID, or critical system processes.
    /// </summary>
    public static bool ValidateProcessTarget(
        int pid,
        string? processName,
        out string refusalReason,
        int? currentPidOverride = null)
    {
        refusalReason = string.Empty;
        if (pid <= 4)
        {
            refusalReason = $"Refused: PID {pid} is a protected system process.";
            return false;
        }

        int selfPid = currentPidOverride ?? Environment.ProcessId;
        if (pid == selfPid)
        {
            refusalReason = "Refused: cannot isolate or terminate BigMac's own process.";
            return false;
        }

        if (!string.IsNullOrWhiteSpace(processName))
        {
            var stem = Path.GetFileNameWithoutExtension(processName.Trim());
            if (ProtectedProcessNames.Contains(stem))
            {
                refusalReason = $"Refused: '{processName}' is a protected Windows system process.";
                return false;
            }
        }

        return true;
    }

    /// <summary>
    /// Suspends (freezes) a suspicious process using Windows NtSuspendProcess.
    /// Guarded cleanly on non-Windows platforms so cross-platform tests never crash.
    /// </summary>
    public static ProcessActionOutcome SuspendProcess(int pid, string? processName = null, bool dryRun = false, int? currentPidOverride = null)
    {
        if (!ValidateProcessTarget(pid, processName, out var reason, currentPidOverride))
            return new ProcessActionOutcome(false, pid, "isolate", reason);

        if (dryRun)
            return new ProcessActionOutcome(true, pid, "isolate", $"Isolated {processName ?? $"PID {pid}"} (PID {pid}) — paused.");

        if (!OperatingSystem.IsWindows())
            return new ProcessActionOutcome(false, pid, "isolate", "Process suspension (NtSuspendProcess) is only available on Windows.");

        var handle = OpenProcess(PROCESS_SUSPEND_RESUME, false, pid);
        if (handle == IntPtr.Zero)
        {
            int err = Marshal.GetLastWin32Error();
            return new ProcessActionOutcome(false, pid, "isolate", $"Could not open PID {pid} for suspend (Win32 error {err} — may require Administrator privileges).");
        }

        try
        {
            int status = NtSuspendProcess(handle);
            if (status != 0)
                return new ProcessActionOutcome(false, pid, "isolate", $"NtSuspendProcess failed for PID {pid} (NTSTATUS 0x{status:X8}).");

            return new ProcessActionOutcome(true, pid, "isolate", $"Isolated {processName ?? $"PID {pid}"} (PID {pid}) — process suspended.");
        }
        finally
        {
            CloseHandle(handle);
        }
    }

    /// <summary>
    /// Resumes a previously suspended process using Windows NtResumeProcess.
    /// </summary>
    public static ProcessActionOutcome ResumeProcess(int pid, string? processName = null, bool dryRun = false, int? currentPidOverride = null)
    {
        if (!ValidateProcessTarget(pid, processName, out var reason, currentPidOverride))
            return new ProcessActionOutcome(false, pid, "resume", reason);

        if (dryRun)
            return new ProcessActionOutcome(true, pid, "resume", $"Resumed {processName ?? $"PID {pid}"} (PID {pid}).");

        if (!OperatingSystem.IsWindows())
            return new ProcessActionOutcome(false, pid, "resume", "Process resume (NtResumeProcess) is only available on Windows.");

        var handle = OpenProcess(PROCESS_SUSPEND_RESUME, false, pid);
        if (handle == IntPtr.Zero)
        {
            int err = Marshal.GetLastWin32Error();
            return new ProcessActionOutcome(false, pid, "resume", $"Could not open PID {pid} for resume (Win32 error {err}).");
        }

        try
        {
            int status = NtResumeProcess(handle);
            if (status != 0)
                return new ProcessActionOutcome(false, pid, "resume", $"NtResumeProcess failed for PID {pid} (NTSTATUS 0x{status:X8}).");

            return new ProcessActionOutcome(true, pid, "resume", $"Resumed {processName ?? $"PID {pid}"} (PID {pid}).");
        }
        finally
        {
            CloseHandle(handle);
        }
    }

    /// <summary>
    /// Terminates a suspicious process via Process.Kill after enforcing protected PID and self-process guardrails.
    /// </summary>
    public static ProcessActionOutcome TerminateProcess(
        int pid,
        string? processName = null,
        bool entireProcessTree = false,
        bool dryRun = false,
        int? currentPidOverride = null)
    {
        if (!ValidateProcessTarget(pid, processName, out var reason, currentPidOverride))
            return new ProcessActionOutcome(false, pid, "terminate", reason);

        if (dryRun)
            return new ProcessActionOutcome(true, pid, "terminate", $"Terminated {processName ?? $"PID {pid}"} (PID {pid}).");

        try
        {
            using var proc = Process.GetProcessById(pid);
            if (!ValidateProcessTarget(proc.Id, proc.ProcessName, out var liveReason, currentPidOverride))
                return new ProcessActionOutcome(false, pid, "terminate", liveReason);

            proc.Kill(entireProcessTree);
            return new ProcessActionOutcome(true, pid, "terminate", $"Terminated {processName ?? proc.ProcessName} (PID {pid}).");
        }
        catch (ArgumentException)
        {
            return new ProcessActionOutcome(false, pid, "terminate", $"Process PID {pid} is no longer running.");
        }
        catch (Exception ex)
        {
            return new ProcessActionOutcome(false, pid, "terminate", $"Could not terminate PID {pid}: {ex.Message}");
        }
    }

    public static bool IsBlockableRemoteAddress(string? addr)
    {
        if (string.IsNullOrWhiteSpace(addr)) return false;
        if (addr is "*" or "0.0.0.0" or "::" or "127.0.0.1" or "::1") return false;
        return IPAddress.TryParse(addr.Trim(), out var ip) && !IPAddress.IsLoopback(ip);
    }

    public static IReadOnlyList<ConnectionEntry> ParseNetstatOutput(
        string netstatOutput,
        IReadOnlyDictionary<int, (string Name, string? Path, string Signer)> processMap)
    {
        var list = new List<ConnectionEntry>();
        int idx = 0;

        foreach (var rawLine in netstatOutput.Replace("\r\n", "\n").Split('\n'))
        {
            var m = NetstatLineRegex().Match(rawLine);
            if (!m.Success) continue;

            var proto = m.Groups[1].Value;
            var localEp = m.Groups[2].Value;
            var remoteEp = m.Groups[3].Value;
            var state = proto == "TCP" ? (m.Groups[4].Success ? m.Groups[4].Value : "UNKNOWN") : "STATELESS";
            if (!int.TryParse(m.Groups[5].Value, out int pid)) continue;

            var (localAddr, localPort) = SplitEndpoint(localEp);
            var (remoteAddr, remotePort) = SplitEndpoint(remoteEp);

            string procName = pid == 0 ? "System Idle" : pid == 4 ? "System" : $"PID {pid}";
            string? exePath = null;
            string signer = pid is 0 or 4 ? "Microsoft Windows" : "Unknown";

            if (processMap.TryGetValue(pid, out var info))
            {
                procName = info.Name;
                exePath = info.Path;
                signer = info.Signer;
            }

            var (risk, signals) = EvaluateRisk(procName, exePath, signer, localAddr, remoteAddr, remotePort, state);
            list.Add(new ConnectionEntry(
                Id: $"conn:{idx++}:{pid}:{localPort}:{remotePort}",
                Protocol: proto,
                Pid: pid,
                ProcessName: procName,
                ExecutablePath: exePath,
                LocalAddress: localAddr,
                LocalPort: localPort,
                RemoteAddress: remoteAddr,
                RemotePort: remotePort,
                State: state,
                Signer: signer,
                Risk: risk,
                Signals: signals));
        }

        return list
            .OrderByDescending(c => c.Risk)
            .ThenBy(c => c.ProcessName, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    public static (RiskLevel Risk, List<string> Signals) EvaluateRisk(
        string processName,
        string? exePath,
        string signer,
        string localAddress,
        string remoteAddress,
        int remotePort,
        string state)
    {
        var signals = new List<string>();
        var risk = RiskLevel.None;

        bool isListeningAll = state.Equals("LISTENING", StringComparison.OrdinalIgnoreCase) &&
                              localAddress is "0.0.0.0" or "::" or "*";
        bool isUnsigned = signer.Contains("Unsigned", StringComparison.OrdinalIgnoreCase) ||
                          signer.Contains("Invalid", StringComparison.OrdinalIgnoreCase);

        if (isListeningAll)
        {
            signals.Add("listening on all network interfaces");
            risk = RiskLevel.Low;
        }

        if (isUnsigned)
        {
            signals.Add("unsigned binary");
            risk = isListeningAll ? RiskLevel.Medium : RiskLevel.Low;
        }

        if (!string.IsNullOrEmpty(exePath))
        {
            var lower = exePath.ToLowerInvariant();
            if (lower.Contains(@"\temp\") || lower.Contains(@"\downloads\") || lower.Contains(@"\users\public\"))
            {
                signals.Add("running from Temp, Downloads, or Public folder");
                risk = RiskLevel.High;
            }
        }

        var stem = Path.GetFileNameWithoutExtension(processName);
        if (LolBinNames.Contains(stem) && !IsLoopbackOrWildcard(remoteAddress))
        {
            signals.Add($"scripting/LOLBin process ({stem}) making external connection");
            risk = (RiskLevel)Math.Max((int)risk, (int)RiskLevel.Medium);
        }

        if (remotePort > 0 && HighRiskPorts.Contains(remotePort) && !IsLoopbackOrWildcard(remoteAddress))
        {
            signals.Add($"remote port {remotePort} commonly associated with C2 / reverse shells");
            risk = RiskLevel.High;
        }

        return (risk, signals);
    }

    private static bool IsLoopbackOrWildcard(string addr)
    {
        if (addr is "*" or "0.0.0.0" or "::" or "127.0.0.1" or "::1") return true;
        return IPAddress.TryParse(addr, out var ip) && IPAddress.IsLoopback(ip);
    }

    public static (string Address, int Port) SplitEndpoint(string endpoint)
    {
        if (string.IsNullOrWhiteSpace(endpoint) || endpoint == "*:*") return ("*", 0);
        if (endpoint.StartsWith('['))
        {
            int close = endpoint.IndexOf(']');
            if (close > 1)
            {
                var addr = endpoint[1..close];
                int port = 0;
                if (close + 2 < endpoint.Length && endpoint[close + 1] == ':')
                    int.TryParse(endpoint[(close + 2)..], out port);
                return (addr, port);
            }
        }

        int lastColon = endpoint.LastIndexOf(':');
        if (lastColon > 0)
        {
            var addr = endpoint[..lastColon];
            int.TryParse(endpoint[(lastColon + 1)..], out int port);
            return (addr, port);
        }

        return (endpoint, 0);
    }

    private static Dictionary<int, (string Name, string? Path, string Signer)> SnapshotProcessInfo()
    {
        var map = new Dictionary<int, (string Name, string? Path, string Signer)>();
        foreach (var proc in Process.GetProcesses())
        {
            try
            {
                string? path = null;
                try { path = proc.MainModule?.FileName; } catch { }
                string signer = InferQuickSigner(path);
                map[proc.Id] = (proc.ProcessName, path, signer);
            }
            catch { }
            finally { proc.Dispose(); }
        }
        return map;
    }

    private static string InferQuickSigner(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return "Protected / System";
        var lower = path.ToLowerInvariant();
        if (lower.StartsWith(@"c:\windows\system32\", StringComparison.Ordinal) ||
            lower.StartsWith(@"c:\windows\syswow64\", StringComparison.Ordinal))
            return "Microsoft Windows";
        if (lower.Contains(@"\temp\") || lower.Contains(@"\downloads\") || lower.Contains(@"\users\public\"))
            return "Unsigned (temp/download)";
        return "Installed binary";
    }

    private static string RunCommand(string fileName, string args)
    {
        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = fileName,
                Arguments = args,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using var p = Process.Start(psi);
            if (p is null) return string.Empty;
            var output = p.StandardOutput.ReadToEnd();
            p.WaitForExit(5000);
            return output;
        }
        catch
        {
            return string.Empty;
        }
    }
}
