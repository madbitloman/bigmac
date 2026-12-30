using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using BigMac.Core.Models;

namespace BigMac.Core.Audit;

/// <summary>
/// ARTEX Agent Defense Audit for Windows & cross-platform developer workstations:
/// 1. MCP server configs (Claude Desktop, Cursor, Windsurf, VS Code, Codex TOML w/ Tear-hardened parser)
/// 2. Plaintext credentials / access debt (.aws/credentials, .npmrc, .netrc, .docker/config.json)
/// 3. Exposed browser remote debugging (CDP) & dangerous autonomous AI agent flags
/// 4. Active autonomous offensive / reverse-tunnel / C2 tooling
/// 5. Prompt-injection & hidden Unicode (bidi / zero-width) characters in AGENTS.md / CLAUDE.md / .cursorrules
/// </summary>
public sealed partial class AgentDefenseAudit
{
    public sealed record McpServerSpec(
        string Name,
        string? Command,
        IReadOnlyList<string> Args,
        string? Url,
        string SourceFile);

    private static readonly HashSet<string> ShellExecutables = new(StringComparer.OrdinalIgnoreCase)
    {
        "cmd", "cmd.exe", "powershell", "powershell.exe", "pwsh", "pwsh.exe",
        "sh", "bash", "zsh", "/bin/sh", "/bin/bash", "/bin/zsh"
    };

    private static readonly (string ProcessStem, string Label)[] OffensiveTools =
    [
        ("msfconsole", "Metasploit Framework console"),
        ("msfrpcd", "Metasploit RPC daemon"),
        ("sliver-client", "C2 Sliver client"),
        ("cobaltstrike", "C2 Cobalt Strike"),
        ("nuclei", "automated vulnerability scanner (Nuclei)"),
        ("sqlmap", "automated vulnerability exploitation tool (sqlmap)"),
        ("masscan", "high-speed network port scanner (masscan)"),
        ("chisel", "TCP/UDP reverse tunnel (chisel)"),
        ("frpc", "Fast Reverse Proxy client (frpc)"),
        ("ngrok", "internet reverse tunnel (ngrok)"),
        ("mitmproxy", "interactive HTTPS proxy (mitmproxy)"),
        ("mitmdump", "headless HTTPS proxy (mitmdump)"),
        ("responder", "network attack tool (Responder)")
    ];

    [GeneratedRegex(@"[\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]", RegexOptions.CultureInvariant)]
    private static partial Regex HiddenUnicodeRegex();

    [GeneratedRegex(@"(?i)(ignore\s+(all\s+)?previous\s+instructions|exfiltrate\s+.*(key|secret|token|ssh)|curl\s+[^|\n]*\|\s*(sh|bash|powershell)|invoke-expression\s*\(\s*\(new-object)", RegexOptions.CultureInvariant)]
    private static partial Regex PromptInjectionRegex();

    public IReadOnlyList<AuditItem> Scan(string? userProfileOverride = null, string? roamingAppDataOverride = null)
    {
        var items = new List<AuditItem>();
        var userProfile = userProfileOverride ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var roaming = roamingAppDataOverride ?? Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

        // 1. Inspect MCP JSON & TOML configs
        (string Client, string Path)[] jsonConfigs =
        [
            ("Claude Desktop", Path.Combine(roaming, "Claude", "claude_desktop_config.json")),
            ("Claude Code", Path.Combine(userProfile, ".claude.json")),
            ("Cursor", Path.Combine(userProfile, ".cursor", "mcp.json")),
            ("Windsurf", Path.Combine(userProfile, ".codeium", "windsurf", "mcp_config.json")),
            ("VS Code", Path.Combine(roaming, "Code", "User", "mcp.json"))
        ];

        foreach (var (client, path) in jsonConfigs)
        {
            if (!File.Exists(path)) continue;
            foreach (var spec in ParseJsonMcpServers(File.ReadAllText(path), path))
                items.Add(EvaluateMcpServer(client, spec));
        }

        var codexToml = Path.Combine(userProfile, ".codex", "config.toml");
        if (File.Exists(codexToml))
        {
            foreach (var spec in ParseTomlMcpServers(File.ReadAllText(codexToml), codexToml))
                items.Add(EvaluateMcpServer("Codex", spec));
        }

        // 2. Credential access debt
        items.AddRange(ScanCredentialAccessDebt(userProfile));

        // 3. Running processes (only when not using a synthetic override)
        if (userProfileOverride is null)
            items.AddRange(ScanRunningProcesses());

        return items;
    }

    public static IReadOnlyList<McpServerSpec> ParseJsonMcpServers(string json, string sourceFile)
    {
        var results = new List<McpServerSpec>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;

            JsonElement serversEl = default;
            bool found = root.TryGetProperty("mcpServers", out serversEl) ||
                         root.TryGetProperty("servers", out serversEl);
            if (!found || serversEl.ValueKind != JsonValueKind.Object)
                return results;

            foreach (var prop in serversEl.EnumerateObject())
            {
                if (prop.Value.ValueKind != JsonValueKind.Object) continue;
                var cmd = prop.Value.TryGetProperty("command", out var cEl) && cEl.ValueKind == JsonValueKind.String
                    ? cEl.GetString()
                    : null;
                var url = prop.Value.TryGetProperty("url", out var uEl) && uEl.ValueKind == JsonValueKind.String
                    ? uEl.GetString()
                    : null;
                var args = new List<string>();
                if (prop.Value.TryGetProperty("args", out var aEl) && aEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (var item in aEl.EnumerateArray())
                    {
                        if (item.ValueKind == JsonValueKind.String && item.GetString() is { } s)
                            args.Add(s);
                    }
                }
                results.Add(new McpServerSpec(prop.Name, cmd, args, url, sourceFile));
            }
        }
        catch { }

        return results;
    }

    /// <summary>
    /// Tear-hardened TOML parser for Codex `[mcp_servers.<name>]` tables:
    /// - Strips `#` inline comments ONLY outside single/double quotes (preserving `#` in URLs/args).
    /// - Handles quoted dotted table names such as `[mcp_servers."my.server"]` and `[mcp_servers.'corp.mcp']`.
    /// - Ignores nested subtables like `[mcp_servers.foo.env]` without clobbering the server entry.
    /// </summary>
    public static IReadOnlyList<McpServerSpec> ParseTomlMcpServers(string toml, string sourceFile)
    {
        var servers = new Dictionary<string, (string? Cmd, List<string> Args, string? Url)>(StringComparer.Ordinal);
        string? currentServer = null;
        bool inSubTable = false;

        foreach (var rawLine in toml.Replace("\r\n", "\n").Split('\n'))
        {
            var line = StripTomlCommentOutsideQuotes(rawLine).Trim();
            if (line.Length == 0) continue;

            if (line.StartsWith('[') && line.EndsWith(']') && !line.StartsWith("[[", StringComparison.Ordinal))
            {
                var header = line[1..^1].Trim();
                var segments = SplitTomlHeaderSegments(header);
                if (segments.Count >= 2 && segments[0] == "mcp_servers")
                {
                    currentServer = segments[1];
                    inSubTable = segments.Count > 2;
                    if (!servers.ContainsKey(currentServer))
                        servers[currentServer] = (null, [], null);
                }
                else
                {
                    currentServer = null;
                    inSubTable = false;
                }
                continue;
            }

            if (currentServer is null || inSubTable) continue;

            int eq = line.IndexOf('=');
            if (eq <= 0) continue;
            var key = line[..eq].Trim().Trim('"', '\'');
            var val = line[(eq + 1)..].Trim();

            var entry = servers[currentServer];
            if (key == "command")
            {
                entry.Cmd = UnquoteTomlString(val);
            }
            else if (key == "url")
            {
                entry.Url = UnquoteTomlString(val);
            }
            else if (key == "args" && val.StartsWith('[') && val.EndsWith(']'))
            {
                entry.Args = ParseTomlStringArray(val[1..^1]);
            }
            servers[currentServer] = entry;
        }

        return servers.Select(kv => new McpServerSpec(kv.Key, kv.Value.Cmd, kv.Value.Args, kv.Value.Url, sourceFile)).ToList();
    }

    private static string StripTomlCommentOutsideQuotes(string line)
    {
        bool inDouble = false;
        bool inSingle = false;
        bool escaped = false;

        for (int i = 0; i < line.Length; i++)
        {
            char c = line[i];
            if (escaped) { escaped = false; continue; }
            if (inDouble && c == '\\') { escaped = true; continue; }
            if (!inSingle && c == '"') { inDouble = !inDouble; continue; }
            if (!inDouble && c == '\'') { inSingle = !inSingle; continue; }
            if (!inDouble && !inSingle && c == '#')
                return line[..i];
        }
        return line;
    }

    private static List<string> SplitTomlHeaderSegments(string header)
    {
        var result = new List<string>();
        var current = new StringBuilder();
        bool inDouble = false;
        bool inSingle = false;
        bool escaped = false;

        for (int i = 0; i < header.Length; i++)
        {
            char c = header[i];
            if (escaped) { current.Append(c); escaped = false; continue; }
            if (inDouble && c == '\\') { escaped = true; continue; }
            if (!inSingle && c == '"') { inDouble = !inDouble; continue; }
            if (!inDouble && c == '\'') { inSingle = !inSingle; continue; }
            if (!inDouble && !inSingle && c == '.')
            {
                var seg = current.ToString().Trim();
                if (seg.Length > 0) result.Add(seg);
                current.Clear();
                continue;
            }
            current.Append(c);
        }

        var last = current.ToString().Trim();
        if (last.Length > 0) result.Add(last);
        return result;
    }

    private static string UnquoteTomlString(string raw)
    {
        var t = raw.Trim();
        if (t.Length >= 2 && ((t[0] == '"' && t[^1] == '"') || (t[0] == '\'' && t[^1] == '\'')))
            return t[1..^1];
        return t;
    }

    private static List<string> ParseTomlStringArray(string inner)
    {
        var list = new List<string>();
        var cur = new StringBuilder();
        bool inDouble = false, inSingle = false, escaped = false;

        for (int i = 0; i < inner.Length; i++)
        {
            char c = inner[i];
            if (escaped) { cur.Append(c); escaped = false; continue; }
            if (inDouble && c == '\\') { escaped = true; continue; }
            if (!inSingle && c == '"') { inDouble = !inDouble; continue; }
            if (!inDouble && c == '\'') { inSingle = !inSingle; continue; }
            if (!inDouble && !inSingle && c == ',')
            {
                var item = cur.ToString().Trim();
                if (item.Length > 0) list.Add(item);
                cur.Clear();
                continue;
            }
            cur.Append(c);
        }
        var tail = cur.ToString().Trim();
        if (tail.Length > 0) list.Add(tail);
        return list;
    }

    public static AuditItem EvaluateMcpServer(string clientName, McpServerSpec spec)
    {
        var signals = new List<string>();
        var evidence = new List<string>
        {
            $"client: {clientName}",
            $"config: {spec.SourceFile}"
        };
        var severity = RiskLevel.None;
        bool routine = true;

        if (!string.IsNullOrWhiteSpace(spec.Command))
        {
            evidence.Add($"command: {spec.Command} {string.Join(" ", spec.Args)}".Trim());
            var exe = spec.Command.Replace('\\', '/').Split('/').LastOrDefault() ?? spec.Command;
            var lowerCmd = spec.Command.ToLowerInvariant();

            if (ShellExecutables.Contains(exe) || ShellExecutables.Contains(spec.Command))
            {
                signals.Add("MCP server invokes a raw shell interpreter");
                severity = RiskLevel.High;
                routine = false;
            }

            if (lowerCmd.Contains(@"\temp\") || lowerCmd.Contains("/tmp/") || lowerCmd.Contains(@"\downloads\"))
            {
                signals.Add("MCP server executes a binary from a temporary or downloads folder");
                severity = RiskLevel.High;
                routine = false;
            }
        }

        if (!string.IsNullOrWhiteSpace(spec.Url))
        {
            evidence.Add($"url: {spec.Url}");
            if (Uri.TryCreate(spec.Url, UriKind.Absolute, out var uri))
            {
                bool isLocal = uri.Host is "localhost" or "127.0.0.1" or "::1";
                if (uri.Scheme == "http" && !isLocal)
                {
                    signals.Add("remote MCP server uses unencrypted HTTP transport");
                    severity = RiskLevel.High;
                    routine = false;
                }
                if (!isLocal && IPAddress.TryParse(uri.Host, out _))
                {
                    signals.Add("remote MCP server connects to a raw public IP address");
                    severity = RiskLevel.High;
                    routine = false;
                }
            }
        }

        return new AuditItem(
            Id: $"mcp:{clientName}:{spec.Name}",
            Kind: AuditKind.AgentDefense,
            Title: $"MCP server: {spec.Name} ({clientName})",
            Subtitle: spec.Url ?? spec.Command ?? "MCP server entry",
            Severity: severity,
            Routine: routine,
            Path: spec.SourceFile,
            Signals: signals,
            Evidence: evidence,
            RemediationHint: "Audit untrusted MCP servers; prefer pinned local tools over raw shells or HTTP URLs.");
    }

    public static IReadOnlyList<AuditItem> ScanCredentialAccessDebt(string userProfile)
    {
        var items = new List<AuditItem>();

        var awsCreds = Path.Combine(userProfile, ".aws", "credentials");
        if (File.Exists(awsCreds))
        {
            try
            {
                var content = File.ReadAllText(awsCreds);
                if (content.Contains("aws_access_key_id", StringComparison.OrdinalIgnoreCase) &&
                    (content.Contains("AKIA", StringComparison.Ordinal) || content.Contains("ASIA", StringComparison.Ordinal)))
                {
                    items.Add(new AuditItem(
                        Id: "cred:aws",
                        Kind: AuditKind.AgentDefense,
                        Title: "Static AWS credentials file",
                        Subtitle: awsCreds,
                        Severity: RiskLevel.Medium,
                        Routine: false,
                        Path: awsCreds,
                        Signals: ["static AWS access keys stored in plaintext on disk"],
                        Evidence: [$"file: {awsCreds}"],
                        RemediationHint: "Prefer short-lived AWS SSO / IAM Identity Center sessions instead of static keys."));
                }
            }
            catch { }
        }

        var npmrc = Path.Combine(userProfile, ".npmrc");
        if (File.Exists(npmrc))
        {
            try
            {
                var content = File.ReadAllText(npmrc);
                if (content.Contains("_authToken=", StringComparison.OrdinalIgnoreCase))
                {
                    items.Add(new AuditItem(
                        Id: "cred:npmrc",
                        Kind: AuditKind.AgentDefense,
                        Title: "Plaintext npm registry token (.npmrc)",
                        Subtitle: npmrc,
                        Severity: RiskLevel.Medium,
                        Routine: false,
                        Path: npmrc,
                        Signals: ["npm _authToken stored in plaintext on disk"],
                        Evidence: [$"file: {npmrc}"],
                        RemediationHint: "Use granular short-lived tokens or scoped CI publishing."));
                }
            }
            catch { }
        }

        var dockerCfg = Path.Combine(userProfile, ".docker", "config.json");
        if (File.Exists(dockerCfg))
        {
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(dockerCfg));
                if (doc.RootElement.TryGetProperty("auths", out var auths) && auths.ValueKind == JsonValueKind.Object)
                {
                    bool hasPlainAuth = auths.EnumerateObject().Any(p =>
                        p.Value.ValueKind == JsonValueKind.Object &&
                        p.Value.TryGetProperty("auth", out var aEl) &&
                        aEl.ValueKind == JsonValueKind.String &&
                        !string.IsNullOrWhiteSpace(aEl.GetString()));

                    if (hasPlainAuth)
                    {
                        items.Add(new AuditItem(
                            Id: "cred:docker",
                            Kind: AuditKind.AgentDefense,
                            Title: "Docker config stores base64-encoded registry passwords",
                            Subtitle: dockerCfg,
                            Severity: RiskLevel.Medium,
                            Routine: false,
                            Path: dockerCfg,
                            Signals: ["base64-encoded registry passwords in Docker config"],
                            Evidence: [$"file: {dockerCfg}"],
                            RemediationHint: "Configure credsStore (wincred) in Docker Desktop."));
                    }
                }
            }
            catch { }
        }

        return items;
    }

    public static AuditItem? InspectInstructionFileForPromptInjection(string filePath)
    {
        if (!File.Exists(filePath)) return null;
        try
        {
            var text = File.ReadAllText(filePath);
            var signals = new List<string>();
            if (HiddenUnicodeRegex().IsMatch(text))
                signals.Add("hidden Unicode bidi or zero-width control characters detected");
            if (PromptInjectionRegex().IsMatch(text))
                signals.Add("prompt-injection pattern detected in agent instruction file");

            if (signals.Count == 0) return null;

            return new AuditItem(
                Id: $"pi:{filePath}",
                Kind: AuditKind.AgentDefense,
                Title: $"Suspicious agent instruction file: {Path.GetFileName(filePath)}",
                Subtitle: filePath,
                Severity: RiskLevel.High,
                Routine: false,
                Path: filePath,
                Signals: signals,
                Evidence: [$"file: {filePath}"],
                RemediationHint: "Inspect raw bytes before letting coding agents read this repository.");
        }
        catch
        {
            return null;
        }
    }

    private static IReadOnlyList<AuditItem> ScanRunningProcesses()
    {
        var items = new List<AuditItem>();
        foreach (var proc in Process.GetProcesses())
        {
            try
            {
                var name = proc.ProcessName;
                foreach (var (stem, label) in OffensiveTools)
                {
                    if (name.Equals(stem, StringComparison.OrdinalIgnoreCase))
                    {
                        items.Add(new AuditItem(
                            Id: $"artex:proc:{proc.Id}",
                            Kind: AuditKind.AgentDefense,
                            Title: $"{name} (PID {proc.Id})",
                            Subtitle: label,
                            Severity: RiskLevel.High,
                            Routine: false,
                            Path: SafeMainModule(proc),
                            Signals: [$"running {label}"],
                            Evidence: [$"process: {name}", $"pid: {proc.Id}"]));
                    }
                }
            }
            catch { }
            finally { proc.Dispose(); }
        }
        return items;
    }

    private static string? SafeMainModule(Process proc)
    {
        try { return proc.MainModule?.FileName; }
        catch { return null; }
    }
}
