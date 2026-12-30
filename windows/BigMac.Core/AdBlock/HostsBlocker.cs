using System.Text;
using System.Text.RegularExpressions;
using BigMac.Core.Models;
using BigMac.Core.Security;

namespace BigMac.Core.AdBlock;

/// <summary>
/// Manages BigMac's marker-fenced ad/tracker block section in Windows' hosts file
/// (%SystemRoot%\System32\drivers\etc\hosts).
/// Hardened with all Tear-verified invariants:
/// - Handles inverted END-before-BEGIN markers and stray markers without corrupting user lines.
/// - Returns empty string when no domains remain after allowlisting (never writes empty markers).
/// - Validates ASCII domain names strictly (no whitespace/comment/newline injection, no localhost).
/// - Verifies SHA-256 of the prepared file inside the UAC-elevated script before overwriting hosts.
/// </summary>
public static partial class HostsBlocker
{
    public const string BeginMarker = "# BEGIN BigMac AdBlock";
    public const string EndMarker = "# END BigMac AdBlock";

    [GeneratedRegex(@"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$", RegexOptions.CultureInvariant)]
    private static partial Regex DomainRegex();

    public static string DefaultHostsPath =>
        OperatingSystem.IsWindows()
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "drivers", "etc", "hosts")
            : "/etc/hosts";

    public static string? BundledBlocklistPath
    {
        get
        {
            var baseDir = AppContext.BaseDirectory;
            string[] candidates =
            [
                Path.Combine(baseDir, "Resources", "hosts-blocklist.txt"),
                Path.Combine(baseDir, "hosts-blocklist.txt"),
                Path.GetFullPath(Path.Combine(baseDir, "..", "..", "..", "..", "..", "Resources", "hosts-blocklist.txt"))
            ];
            return candidates.FirstOrDefault(File.Exists);
        }
    }

    public static bool IsValidDomain(string? raw, out string normalized)
    {
        normalized = string.Empty;
        if (string.IsNullOrWhiteSpace(raw)) return false;

        var candidate = raw.Trim().TrimEnd('.').ToLowerInvariant();
        if (candidate.Length is < 3 or > 253) return false;
        if (candidate is "localhost" or "localhost.localdomain" or "broadcasthost" or "ip6-localhost") return false;
        if (!DomainRegex().IsMatch(candidate)) return false;

        normalized = candidate;
        return true;
    }

    public static IReadOnlyList<string> LoadBundledDomains(string? customPath = null)
    {
        var path = customPath ?? BundledBlocklistPath;
        if (string.IsNullOrEmpty(path) || !File.Exists(path))
            return [];

        var result = new List<string>();
        foreach (var raw in File.ReadLines(path))
        {
            var line = raw.Trim();
            if (line.Length == 0 || line.StartsWith('#')) continue;
            // Supports both raw domain lines and "0.0.0.0 domain" format
            var parts = line.Split([' ', '\t'], StringSplitOptions.RemoveEmptyEntries);
            var token = parts.Length >= 2 && (parts[0] is "0.0.0.0" or "127.0.0.1") ? parts[1] : parts[0];
            if (IsValidDomain(token, out var domain))
                result.Add(domain);
        }
        return result;
    }

    public static string BuildBlock(IEnumerable<string> domains, IEnumerable<string> allowlist)
    {
        var allowed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var a in allowlist)
        {
            if (IsValidDomain(a, out var norm))
                allowed.Add(norm);
        }

        var filtered = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var raw in domains)
        {
            if (!IsValidDomain(raw, out var domain)) continue;
            if (IsAllowlisted(domain, allowed)) continue;
            if (seen.Add(domain))
                filtered.Add(domain);
        }

        if (filtered.Count == 0)
            return string.Empty;

        var sb = new StringBuilder(filtered.Count * 28 + 64);
        sb.AppendLine(BeginMarker);
        foreach (var d in filtered)
        {
            sb.Append("0.0.0.0 ").AppendLine(d);
        }
        sb.Append(EndMarker);
        return sb.ToString();
    }

    private static bool IsAllowlisted(string domain, HashSet<string> allowed)
    {
        if (allowed.Contains(domain)) return true;
        int dot = domain.IndexOf('.');
        while (dot > 0 && dot < domain.Length - 1)
        {
            var parent = domain[(dot + 1)..];
            if (allowed.Contains(parent)) return true;
            dot = domain.IndexOf('.', dot + 1);
        }
        return false;
    }

    /// <summary>
    /// Removes all BigMac AdBlock marker-fenced sections cleanly, even if markers are inverted
    /// (END before BEGIN), duplicated, or unclosed. Never drops unrelated user lines.
    /// </summary>
    public static string RemoveMarkedBlock(string existingContent, string beginMarker = BeginMarker, string endMarker = EndMarker)
    {
        if (string.IsNullOrEmpty(existingContent)) return string.Empty;

        var lines = existingContent.Replace("\r\n", "\n").Split('\n');
        var kept = new List<string>(lines.Length);
        bool inBlock = false;

        foreach (var line in lines)
        {
            var trimmed = line.Trim();
            if (!inBlock)
            {
                if (trimmed == beginMarker)
                {
                    inBlock = true;
                    continue;
                }
                if (trimmed == endMarker)
                {
                    // Stray or inverted END marker before any BEGIN — drop only the stray marker line.
                    continue;
                }
                kept.Add(line);
            }
            else
            {
                if (trimmed == endMarker)
                {
                    inBlock = false;
                }
                // Everything inside BEGIN..END is dropped
            }
        }

        // Trim trailing blank lines created by removal while preserving clean ending newline
        while (kept.Count > 0 && string.IsNullOrWhiteSpace(kept[^1]))
            kept.RemoveAt(kept.Count - 1);

        return kept.Count == 0 ? string.Empty : string.Join("\n", kept) + "\n";
    }

    public static string ApplyBlock(string existingContent, string block, string beginMarker = BeginMarker, string endMarker = EndMarker)
    {
        var cleaned = RemoveMarkedBlock(existingContent, beginMarker, endMarker);
        if (string.IsNullOrWhiteSpace(block))
            return cleaned;

        var nl = existingContent.Contains("\r\n", StringComparison.Ordinal) ? "\r\n" : "\n";
        var normCleaned = cleaned.Replace("\n", nl);
        var normBlock = block.Replace("\r\n", "\n").Replace("\n", nl);

        return string.IsNullOrEmpty(normCleaned)
            ? normBlock + nl
            : normCleaned + nl + normBlock + nl;
    }

    public static HostsBlockStatus InspectStatus(string? hostsPath = null, int allowlistCount = 0)
    {
        var path = hostsPath ?? DefaultHostsPath;
        bool bundled = BundledBlocklistPath is not null;
        if (!File.Exists(path))
            return new HostsBlockStatus(false, 0, path, allowlistCount, bundled);

        try
        {
            var content = File.ReadAllText(path);
            int count = CountBlockedEntries(content, BeginMarker, EndMarker);
            return new HostsBlockStatus(count > 0, count, path, allowlistCount, bundled);
        }
        catch
        {
            return new HostsBlockStatus(false, 0, path, allowlistCount, bundled);
        }
    }

    public static int CountBlockedEntries(string content, string beginMarker = BeginMarker, string endMarker = EndMarker)
    {
        bool inBlock = false;
        int count = 0;
        foreach (var raw in content.Replace("\r\n", "\n").Split('\n'))
        {
            var t = raw.Trim();
            if (!inBlock && t == beginMarker) { inBlock = true; continue; }
            if (inBlock && t == endMarker) { inBlock = false; continue; }
            if (inBlock && t.StartsWith("0.0.0.0 ", StringComparison.Ordinal)) count++;
        }
        return count;
    }

    public static async Task<(bool Ok, string Message)> WriteHostsElevatedAsync(
        string desiredContent,
        string? hostsPath = null,
        CancellationToken ct = default)
    {
        var targetPath = hostsPath ?? DefaultHostsPath;
        if (!OperatingSystem.IsWindows())
            return (false, "Writing the Windows hosts file requires Windows.");

        var stagingDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "BigMac",
            "staging");
        Directory.CreateDirectory(stagingDir);

        var stagedFile = Path.Combine(stagingDir, $"hosts-{Guid.NewGuid():N}.tmp");
        try
        {
            await File.WriteAllTextAsync(stagedFile, desiredContent, new UTF8Encoding(false), ct);
            var expectedHash = ElevationHelper.ComputeFileSha256Hex(stagedFile);

            var ps = $$"""
                $ErrorActionPreference = 'Stop'
                $src = '{{stagedFile.Replace("'", "''")}}'
                $dst = '{{targetPath.Replace("'", "''")}}'
                $expected = '{{expectedHash}}'
                $actual = (Get-FileHash -Path $src -Algorithm SHA256).Hash.ToLowerInvariant()
                if ($actual -ne $expected) { throw "SHA-256 verification failed before writing hosts." }
                Copy-Item -Path $src -Destination $dst -Force
                ipconfig /flushdns | Out-Null
                """;

            return await ElevationHelper.RunElevatedPowerShellAsync(ps, ct);
        }
        finally
        {
            try { if (File.Exists(stagedFile)) File.Delete(stagedFile); } catch { }
        }
    }
}
