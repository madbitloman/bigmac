using BigMac.Core.Security;
using Xunit;

namespace BigMac.Tests;

public sealed class RedactTests
{
    [Fact]
    public void ScrubsAllSecretTypesAndUserPaths()
    {
        var raw = """
            path=C:\Users\Oleks\secrets\env
            aws_id=AKIAIOSFODNN7EXAMPLE
            aws_sts=ASIAIOSFODNN7EXAMPLE
            gh_classic=ghp_1234567890abcdef1234567890abcdef1234
            gh_fine=github_pat_11ABCDEFG_0123456789abcdef0123456789abcdef
            slack=xoxb-123456789012-123456789012-abcdefghijklmnop
            anthropic=sk-ant-api03-abcdefghijklmnop12345678
            url=https://admin:SuperSecretPass@internal.example.com/api
            Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.payload.sig
            """;

        var scrubbed = Redact.Scrub(raw);
        Assert.DoesNotContain("Oleks", scrubbed);
        Assert.DoesNotContain("AKIAIOSFODNN7EXAMPLE", scrubbed);
        Assert.DoesNotContain("ASIAIOSFODNN7EXAMPLE", scrubbed);
        Assert.DoesNotContain("ghp_1234567890", scrubbed);
        Assert.DoesNotContain("github_pat_11ABCDEFG", scrubbed);
        Assert.DoesNotContain("xoxb-123456789012", scrubbed);
        Assert.DoesNotContain("sk-ant-api03", scrubbed);
        Assert.DoesNotContain("SuperSecretPass", scrubbed);
        Assert.DoesNotContain("eyJhbGciOi", scrubbed);
    }
}
