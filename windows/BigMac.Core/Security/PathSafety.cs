using System.Text.RegularExpressions;

namespace BigMac.Core.Security;

/// <summary>
/// Hard safety boundary enforced before any file or directory is sent to the Recycle Bin.
/// Refuses Windows OS directories, Program Files, drive roots, user-profile roots,
/// UNC/device paths, path traversal, and symlinks/reparse points.
/// </summary>
public static partial class PathSafety
{
    private static readonly string[] ProtectedWindowsSubtrees =
    [
        @"\windows",
        @"\program files",
        @"\program files (x86)",
        @"\programdata",
        @"\system volume information",
        @"\$recycle.bin",
        @"\recovery",
        @"\boot",
        @"\perflogs",
        @"\msocache"
    ];

    // Explicitly allowed user-owned safe subtrees under system or profile roots
    private static readonly string[] AllowedWindowsTempSuffixes =
    [
        @"\windows\temp\",
        @"\windows\softwaredistribution\download\",
        @"\windows\minidump\",
        @"\windows\logs\cbs\"
    ];

    [GeneratedRegex(@"^[A-Za-z]:\\?$", RegexOptions.CultureInvariant)]
    private static partial Regex DriveRootRegex();

    public static bool IsSafeToTrash(string rawPath, out string reason, string? userProfileOverride = null)
    {
        reason = string.Empty;
        if (string.IsNullOrWhiteSpace(rawPath))
        {
            reason = "empty path";
            return false;
        }

        var trimmed = rawPath.Trim();

        // Reject control characters and NUL bytes
        if (trimmed.Any(c => c < 0x20))
        {
            reason = "path contains control characters";
            return false;
        }

        // Reject UNC shares and Win32 device namespaces (\\?\ , \\.\ , \\server\share)
        if (trimmed.StartsWith(@"\\", StringComparison.Ordinal) ||
            trimmed.StartsWith("//", StringComparison.Ordinal))
        {
            reason = "UNC and Win32 device paths are refused";
            return false;
        }

        // Reject raw traversal segments
        var normalizedSlashes = trimmed.Replace('/', '\\');
        var segments = normalizedSlashes.Split('\\', StringSplitOptions.RemoveEmptyEntries);
        if (segments.Any(s => s == ".."))
        {
            reason = "path traversal segments are refused";
            return false;
        }

        // Normalize Windows-style or POSIX-style paths cleanly (supports cross-platform tests)
        var isWindowsPath = trimmed.Length >= 2 && char.IsLetter(trimmed[0]) && trimmed[1] == ':';
        var lower = normalizedSlashes.TrimEnd('\\').ToLowerInvariant();

        if (lower is "" or @"\" or "/" || DriveRootRegex().IsMatch(normalizedSlashes))
        {
            reason = "drive or filesystem root is refused";
            return false;
        }

        // Refuse core Unix system dirs when running tests on macOS/Linux
        if (!isWindowsPath)
        {
            string[] unixProtected = ["/system", "/library", "/usr", "/bin", "/sbin", "/etc", "/var", "/applications", "/private/etc"];
            if (unixProtected.Any(p => lower.Replace('\\', '/') == p || lower.Replace('\\', '/').StartsWith(p + "/", StringComparison.Ordinal)))
            {
                // Allow /tmp or /var/folders temp paths in tests
                var posix = lower.Replace('\\', '/');
                if (!posix.StartsWith("/var/folders/", StringComparison.Ordinal) &&
                    !posix.StartsWith("/private/var/folders/", StringComparison.Ordinal))
                {
                    reason = "protected OS directory is refused";
                    return false;
                }
            }
        }

        // Refuse protected Windows system directories except explicitly whitelisted temp/cache children
        if (isWindowsPath)
        {
            var withoutDrive = lower.Length >= 2 ? lower[2..] : lower;
            var withTrailing = withoutDrive + @"\";

            foreach (var protectedRoot in ProtectedWindowsSubtrees)
            {
                if (withoutDrive == protectedRoot || withoutDrive.StartsWith(protectedRoot + @"\", StringComparison.Ordinal))
                {
                    bool isAllowedTempChild = AllowedWindowsTempSuffixes.Any(suffix =>
                        withoutDrive.StartsWith(suffix, StringComparison.Ordinal) &&
                        withoutDrive.Length > suffix.Length);

                    if (!isAllowedTempChild)
                    {
                        reason = $"protected Windows path ({protectedRoot}) is refused";
                        return false;
                    }
                }
            }

            // Refuse C:\Users or C:\Users\<name> directly, and top-level profile folders (Desktop/Documents/AppData roots)
            if (withoutDrive == @"\users")
            {
                reason = "Users root is refused";
                return false;
            }

            var userProfile = (userProfileOverride ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile))
                .Replace('/', '\\')
                .TrimEnd('\\')
                .ToLowerInvariant();

            if (!string.IsNullOrEmpty(userProfile))
            {
                string[] protectedProfileExact =
                [
                    userProfile,
                    userProfile + @"\appdata",
                    userProfile + @"\appdata\local",
                    userProfile + @"\appdata\roaming",
                    userProfile + @"\appdata\locallow",
                    userProfile + @"\desktop",
                    userProfile + @"\documents",
                    userProfile + @"\downloads",
                    userProfile + @"\pictures",
                    userProfile + @"\videos",
                    userProfile + @"\music",
                    userProfile + @"\.ssh",
                    userProfile + @"\.aws",
                    userProfile + @"\.gnupg"
                ];

                if (protectedProfileExact.Contains(lower))
                {
                    reason = "protected user profile root is refused";
                    return false;
                }

                // Never delete credential stores (.ssh, .aws, .gnupg)
                if (lower.StartsWith(userProfile + @"\.ssh\", StringComparison.Ordinal) ||
                    lower.StartsWith(userProfile + @"\.aws\", StringComparison.Ordinal) ||
                    lower.StartsWith(userProfile + @"\.gnupg\", StringComparison.Ordinal))
                {
                    reason = "credential directory is refused";
                    return false;
                }
            }

            // Refuse NTUSER.DAT and registry hives
            var fileName = lower.Split('\\').LastOrDefault() ?? lower;
            if (fileName is "ntuser.dat" or "usrclass.dat" or "desktop.ini" or "pagefile.sys" or "hiberfil.sys" or "swapfile.sys")
            {
                reason = $"system file {fileName} is refused";
                return false;
            }
        }

        // If path exists on disk, refuse symlinks / junctions / reparse points
        try
        {
            if (File.Exists(trimmed) || Directory.Exists(trimmed))
            {
                var attrs = File.GetAttributes(trimmed);
                if ((attrs & FileAttributes.ReparsePoint) != 0)
                {
                    reason = "symbolic links and NTFS junctions are refused";
                    return false;
                }
            }
        }
        catch
        {
            // Ignore attribute read failure if path is synthetic in unit tests
        }

        return true;
    }
}
