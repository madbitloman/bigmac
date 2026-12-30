using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using BigMac.Core.Models;
using BigMac.Core.Security;

namespace BigMac.Core.Audit;

/// <summary>
/// Optional, strictly opt-in AI triage for flagged security audit items.
/// - Never runs unless the user explicitly enables it and clicks Ask AI.
/// - Redacts all secrets and user profile paths via Redact.Scrub before sending.
/// - Disables HTTP redirects (`AllowAutoRedirect = false`) whenever an API key is attached.
/// - Never lowers the severity of a known MITRE ATT&CK match.
/// </summary>
public sealed class AiTriageClient
{
    public static string BuildRedactedPrompt(IEnumerable<AuditItem> flaggedItems)
    {
        var sb = new StringBuilder();
        sb.AppendLine("You are reviewing flagged Windows security audit findings from BigMac.");
        sb.AppendLine("Return concise 1-sentence guidance per ID. Never downplay a `known technique:` MITRE ATT&CK match.");
        sb.AppendLine();

        int idx = 1;
        foreach (var item in flaggedItems.Where(i => !i.Routine && i.Severity >= RiskLevel.Low).Take(25))
        {
            sb.AppendLine($"[{idx++}] Kind={item.Kind} Severity={item.Severity}");
            sb.AppendLine($"  Title: {Redact.Scrub(item.Title)}");
            foreach (var sig in item.Signals)
                sb.AppendLine($"  Signal: {Redact.Scrub(sig)}");
            foreach (var ev in item.Evidence.Take(4))
                sb.AppendLine($"  Evidence: {Redact.Scrub(ev)}");
        }
        return sb.ToString();
    }

    public async Task<(bool Ok, string ResponseText)> RunTriageAsync(
        AppSettings settings,
        string apiKey,
        IEnumerable<AuditItem> flaggedItems,
        CancellationToken ct = default)
    {
        var prompt = BuildRedactedPrompt(flaggedItems);
        var handler = new HttpClientHandler
        {
            AllowAutoRedirect = false
        };
        using var client = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(30) };

        try
        {
            if (settings.AiProvider.Equals("Anthropic", StringComparison.OrdinalIgnoreCase))
            {
                if (string.IsNullOrWhiteSpace(apiKey))
                    return (false, "Set an Anthropic API key in Settings or ANTHROPIC_API_KEY.");

                using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.anthropic.com/v1/messages");
                req.Headers.Add("x-api-key", apiKey.Trim());
                req.Headers.Add("anthropic-version", "2023-06-01");
                var payload = new
                {
                    model = string.IsNullOrWhiteSpace(settings.AiModel) ? "claude-haiku-4-5-20251001" : settings.AiModel,
                    max_tokens = 800,
                    messages = new[] { new { role = "user", content = prompt } }
                };
                req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
                using var resp = await client.SendAsync(req, ct);
                var body = await resp.Content.ReadAsStringAsync(ct);
                if (!resp.IsSuccessStatusCode)
                    return (false, $"Anthropic API HTTP {(int)resp.StatusCode}: {body[..Math.Min(200, body.Length)]}");

                using var doc = JsonDocument.Parse(body);
                var text = doc.RootElement.GetProperty("content")[0].GetProperty("text").GetString() ?? "";
                return (true, text);
            }
            else
            {
                var baseUrl = settings.AiBaseUrl.TrimEnd('/');
                if (!Uri.TryCreate(baseUrl, UriKind.Absolute, out var uri) ||
                    (uri.Scheme != "https" && uri.Host is not ("localhost" or "127.0.0.1")))
                {
                    return (false, "OpenAI-compatible base URL must use HTTPS (or localhost for Ollama/LM Studio).");
                }

                using var req = new HttpRequestMessage(HttpMethod.Post, $"{baseUrl}/chat/completions");
                if (!string.IsNullOrWhiteSpace(apiKey))
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey.Trim());

                var payload = new
                {
                    model = string.IsNullOrWhiteSpace(settings.AiModel) ? "gpt-4o-mini" : settings.AiModel,
                    messages = new[] { new { role = "user", content = prompt } }
                };
                req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
                using var resp = await client.SendAsync(req, ct);
                var body = await resp.Content.ReadAsStringAsync(ct);
                if (!resp.IsSuccessStatusCode)
                    return (false, $"API HTTP {(int)resp.StatusCode}: {body[..Math.Min(200, body.Length)]}");

                using var doc = JsonDocument.Parse(body);
                var text = doc.RootElement.GetProperty("choices")[0].GetProperty("message").GetProperty("content").GetString() ?? "";
                return (true, text);
            }
        }
        catch (Exception ex)
        {
            return (false, ex.Message);
        }
    }
}
