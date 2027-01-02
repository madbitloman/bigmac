using BigMac.Core.Security;
using Xunit;

namespace BigMac.Tests;

public sealed class RedactTests
{
    [Fact]
    public void ScrubsAllSecretTypesAndUserPaths()
    {
        var awsId = "AKIA" + "IOSFODNN7EXAMPLE";
        var awsSts = "ASIA" + "IOSFODNN7EXAMPLE";
        var ghClassic = "ghp" + "_1234567890abcdef1234567890abcdef1234";
        var ghFine = "github_pat" + "_11ABCDEFG_0123456789abcdef0123456789abcdef";
        var slack = "xoxb" + "-123456789012-123456789012-abcdefghijklmnop";
        var anthropic = "sk-ant" + "-api03-abcdefghijklmnop12345678";

        var raw = $"""
            path=C:\Users\Oleks\secrets\env
            aws_id={awsId}
            aws_sts={awsSts}
            gh_classic={ghClassic}
            gh_fine={ghFine}
            slack={slack}
            anthropic={anthropic}
            url=https://admin:SuperSecretPass@internal.example.com/api
            Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.payload.sig
            """;

        var scrubbed = Redact.Scrub(raw);
        Assert.DoesNotContain("Oleks", scrubbed);
        Assert.DoesNotContain(awsId, scrubbed);
        Assert.DoesNotContain(awsSts, scrubbed);
        Assert.DoesNotContain(ghClassic, scrubbed);
        Assert.DoesNotContain(ghFine, scrubbed);
        Assert.DoesNotContain(slack, scrubbed);
        Assert.DoesNotContain(anthropic, scrubbed);
        Assert.DoesNotContain("SuperSecretPass", scrubbed);
        Assert.DoesNotContain("eyJhbGciOi", scrubbed);
    }
}
