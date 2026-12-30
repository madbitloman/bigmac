using System.Text.RegularExpressions;

namespace BigMac.Core.Security;

/// <summary>
/// Redacts secrets, credentials, tokens, and local user profile paths before any audit item
/// leaves the machine (e.g., optional AI triage) or is exported.
/// Incorporates every Tear-verified secret pattern from BigMac macOS v0.3.3.
/// </summary>
public static partial class Redact
{
    [GeneratedRegex(@"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----", RegexOptions.CultureInvariant)]
    private static partial Regex PemKeyRegex();

    [GeneratedRegex(@"\b(?:AKIA|ASIA|ABIA|ACCA)[0-9A-Z]{16}\b", RegexOptions.CultureInvariant)]
    private static partial Regex AwsKeyRegex();

    [GeneratedRegex(@"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b|\bgithub_pat_[A-Za-z0-9_]{20,}\b", RegexOptions.CultureInvariant)]
    private static partial Regex GitHubTokenRegex();

    [GeneratedRegex(@"\bxox[baprs]-[A-Za-z0-9-]{10,}\b", RegexOptions.CultureInvariant)]
    private static partial Regex SlackTokenRegex();

    [GeneratedRegex(@"\bsk-ant-[A-Za-z0-9_-]{16,}\b|\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}\b", RegexOptions.CultureInvariant)]
    private static partial Regex ApiKeyRegex();

    [GeneratedRegex(@"\bAIza[0-9A-Za-z_-]{35}\b", RegexOptions.CultureInvariant)]
    private static partial Regex GoogleKeyRegex();

    [GeneratedRegex(@"(?i)(Bearer\s+)[A-Za-z0-9._~+/-]{12,}=*", RegexOptions.CultureInvariant)]
    private static partial Regex BearerRegex();

    [GeneratedRegex(@"(?i)([a-z][a-z0-9+.-]*://)([^/\s:@]+):([^/\s@]+)@", RegexOptions.CultureInvariant)]
    private static partial Regex UrlCredsRegex();

    [GeneratedRegex(@"(?i)((?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key)\s*[:=]\s*['""]?)([^\s'""&;,]{6,})", RegexOptions.CultureInvariant)]
    private static partial Regex KeyValueSecretRegex();

    [GeneratedRegex(@"[A-Za-z]:\\Users\\[^\\\s""']+", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex WindowsUserPathRegex();

    [GeneratedRegex(@"/Users/[^/\s""']+|/home/[^/\s""']+", RegexOptions.CultureInvariant)]
    private static partial Regex UnixUserPathRegex();

    public static string Scrub(string input, string? userProfile = null)
    {
        if (string.IsNullOrEmpty(input)) return input;

        var s = input;
        if (!string.IsNullOrEmpty(userProfile))
        {
            s = s.Replace(userProfile, "<USER>", StringComparison.OrdinalIgnoreCase);
        }

        s = WindowsUserPathRegex().Replace(s, @"C:\Users\<USER>");
        s = UnixUserPathRegex().Replace(s, "/Users/<USER>");
        s = PemKeyRegex().Replace(s, "[REDACTED_PRIVATE_KEY]");
        s = AwsKeyRegex().Replace(s, "[REDACTED_AWS_KEY]");
        s = GitHubTokenRegex().Replace(s, "[REDACTED_GH_TOKEN]");
        s = SlackTokenRegex().Replace(s, "[REDACTED_SLACK_TOKEN]");
        s = ApiKeyRegex().Replace(s, "[REDACTED_API_KEY]");
        s = GoogleKeyRegex().Replace(s, "[REDACTED_GOOGLE_KEY]");
        s = BearerRegex().Replace(s, "$1[REDACTED_TOKEN]");
        s = UrlCredsRegex().Replace(s, "$1[REDACTED]:[REDACTED]@");
        s = KeyValueSecretRegex().Replace(s, "$1[REDACTED]");
        return s;
    }
}
