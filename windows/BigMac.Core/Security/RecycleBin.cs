using System.Runtime.InteropServices;
using BigMac.Core.Models;

namespace BigMac.Core.Security;

/// <summary>
/// Moves files and directories reversibly to the Windows Recycle Bin via Win32 SHFileOperationW
/// (FO_DELETE + FOF_ALLOWUNDO). Every path is validated through PathSafety before touching disk.
/// </summary>
public static class RecycleBin
{
    private const uint FO_DELETE = 0x0003;
    private const ushort FOF_SILENT = 0x0004;
    private const ushort FOF_NOCONFIRMATION = 0x0010;
    private const ushort FOF_ALLOWUNDO = 0x0040;
    private const ushort FOF_NOERRORUI = 0x0400;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct SHFILEOPSTRUCT
    {
        public IntPtr hwnd;
        public uint wFunc;
        [MarshalAs(UnmanagedType.LPWStr)]
        public string pFrom;
        [MarshalAs(UnmanagedType.LPWStr)]
        public string? pTo;
        public ushort fFlags;
        [MarshalAs(UnmanagedType.Bool)]
        public bool fAnyOperationsAborted;
        public IntPtr hNameMappings;
        [MarshalAs(UnmanagedType.LPWStr)]
        public string? lpszProgressTitle;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SHFileOperationW(ref SHFILEOPSTRUCT fileOp);

    public static TrashOutcome MoveToRecycleBin(IEnumerable<(string Path, long SizeBytes)> targets, bool dryRun = false)
    {
        var failures = new List<string>();
        int succeeded = 0;
        long reclaimed = 0;

        foreach (var (path, size) in targets)
        {
            if (!PathSafety.IsSafeToTrash(path, out var reason))
            {
                failures.Add($"{path}: refused ({reason})");
                continue;
            }

            if (dryRun)
            {
                succeeded++;
                reclaimed += size;
                continue;
            }

            try
            {
                if (!File.Exists(path) && !Directory.Exists(path))
                {
                    failures.Add($"{path}: no longer exists");
                    continue;
                }

                if (OperatingSystem.IsWindows())
                {
                    var op = new SHFILEOPSTRUCT
                    {
                        wFunc = FO_DELETE,
                        pFrom = path + "\0\0",
                        pTo = null,
                        fFlags = FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_NOERRORUI | FOF_SILENT
                    };
                    int code = SHFileOperationW(ref op);
                    if (code != 0 || op.fAnyOperationsAborted)
                    {
                        failures.Add($"{path}: Recycle Bin error 0x{code:X}");
                        continue;
                    }
                }
                else
                {
                    // Safe non-Windows fallback (used only in local macOS tests/preview): move into a reversible staging trash dir in temp
                    var trashRoot = Path.Combine(Path.GetTempPath(), "BigMac-TestTrash");
                    Directory.CreateDirectory(trashRoot);
                    var dest = Path.Combine(trashRoot, $"{Guid.NewGuid():N}-{Path.GetFileName(path)}");
                    if (Directory.Exists(path))
                        Directory.Move(path, dest);
                    else
                        File.Move(path, dest);
                }

                succeeded++;
                reclaimed += size;
            }
            catch (Exception ex)
            {
                failures.Add($"{path}: {ex.Message}");
            }
        }

        return new TrashOutcome(succeeded, reclaimed, failures);
    }
}
