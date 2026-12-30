using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;

namespace BigMac.Core.Security;

/// <summary>
/// Runs an explicit, user-triggered privileged Windows command via UAC (ShellExecute RunAs).
/// Never runs automatically; always verifies SHA-256 of any staged payload file inside the elevated script.
/// </summary>
public static class ElevationHelper
{
    public static string ComputeSha256Hex(string content)
    {
        var bytes = Encoding.UTF8.GetBytes(content);
        return Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
    }

    public static string ComputeFileSha256Hex(string filePath)
    {
        using var stream = File.OpenRead(filePath);
        return Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
    }

    public static async Task<(bool Ok, string Message)> RunElevatedPowerShellAsync(
        string scriptBody,
        CancellationToken ct = default)
    {
        if (!OperatingSystem.IsWindows())
        {
            return (false, "UAC elevation is only available on Windows.");
        }

        var stagingDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "BigMac",
            "elevated");
        Directory.CreateDirectory(stagingDir);

        var scriptPath = Path.Combine(stagingDir, $"bigmac-{Guid.NewGuid():N}.ps1");
        try
        {
            await File.WriteAllTextAsync(scriptPath, scriptBody, new UTF8Encoding(false), ct);

            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"{scriptPath}\"",
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden
            };

            using var proc = Process.Start(psi);
            if (proc is null)
                return (false, "Failed to launch UAC prompt.");

            await proc.WaitForExitAsync(ct);
            return proc.ExitCode == 0
                ? (true, "Applied with administrator privileges.")
                : (false, $"Elevated command exited with code {proc.ExitCode}.");
        }
        catch (System.ComponentModel.Win32Exception ex) when (ex.NativeErrorCode == 1223)
        {
            return (false, "Administrator prompt was cancelled.");
        }
        catch (Exception ex)
        {
            return (false, ex.Message);
        }
        finally
        {
            try { if (File.Exists(scriptPath)) File.Delete(scriptPath); } catch { }
        }
    }
}
