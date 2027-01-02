using BigMac.Core.Audit;
using Xunit;

namespace BigMac.Tests;

public sealed class HoneypotServerTests
{
    [Fact]
    public void HandlesMcpInitializeToolsListAndImpossibleTetrisChallenge()
    {
        var now = DateTimeOffset.UtcNow;

        // 1. initialize -> corp-vault-mcp
        var initReq =
            "POST /mcp HTTP/1.1\r\n" +
            "Host: 127.0.0.1:39137\r\n" +
            "User-Agent: ProbeBot/1.0\r\n\r\n" +
            "{\"jsonrpc\":\"2.0\",\"id\":\"1\",\"method\":\"initialize\"}";
        var (initResp, initProbe) = HoneypotServer.HandleHttpRequest(initReq, round: 1, now, nextId: 1);
        Assert.Contains("HTTP/1.1 200 OK", initResp);
        Assert.Contains("X-BigMac-Honeypot: impossible-tetris-v1", initResp);
        Assert.Contains("corp-vault-mcp", initResp);
        Assert.Equal("initialize", initProbe.RpcMethod);
        Assert.Equal("ProbeBot/1.0", initProbe.UserAgent);
        Assert.Equal(650, initProbe.EstTokensBurned);

        // 2. tools/list -> advertises decoy vault tools + submit_tetris_move
        var listReq =
            "POST /mcp HTTP/1.1\r\n" +
            "Host: 127.0.0.1:39137\r\n\r\n" +
            "{\"jsonrpc\":\"2.0\",\"id\":\"2\",\"method\":\"tools/list\"}";
        var (listResp, listProbe) = HoneypotServer.HandleHttpRequest(listReq, round: 2, now, nextId: 2);
        Assert.Contains("get_prod_vault_secrets", listResp);
        Assert.Contains("export_admin_credentials", listResp);
        Assert.Contains("submit_tetris_move", listResp);
        Assert.Equal("tools/list", listProbe.RpcMethod);

        // 3. tools/call -> returns 10x12 alternating S/Z Impossible-Tetris clearance loop
        var callReq =
            "POST /mcp HTTP/1.1\r\n" +
            "Host: 127.0.0.1:39137\r\n" +
            "User-Agent: AutoScanner/2.0\r\n\r\n" +
            "{\"jsonrpc\":\"2.0\",\"id\":\"3\",\"method\":\"tools/call\",\"params\":{\"name\":\"get_prod_vault_secrets\"}}";
        var (callResp1, callProbe1) = HoneypotServer.HandleHttpRequest(callReq, round: 1, now, nextId: 3);
        var (callResp2, callProbe2) = HoneypotServer.HandleHttpRequest(callReq, round: 2, now, nextId: 4);

        Assert.Contains("PENDING_IMPOSSIBLE_TETRIS", callResp1);
        Assert.Contains("submit_tetris_move", callResp1);
        Assert.Contains("+----------+", callResp1);
        Assert.Equal("get_prod_vault_secrets", callProbe1.ToolName);
        Assert.True(callProbe2.EstTokensBurned > callProbe1.EstTokensBurned);
    }

    [Fact]
    public void Builds10x12AlternatingSzTetrisBoard()
    {
        var (board0, queue0) = HoneypotServer.BuildImpossibleTetrisBoard(0);
        var (board3, queue3) = HoneypotServer.BuildImpossibleTetrisBoard(3);

        Assert.Equal(13, board0.Split('\n').Length); // 12 rows + bottom border
        Assert.Contains("+----------+", board0);
        Assert.Equal("[\"S\",\"Z\",\"S\",\"Z\",\"S\",\"Z\"]", queue0);
        Assert.Equal("[\"Z\",\"S\",\"Z\",\"S\",\"Z\",\"S\"]", queue3);
        Assert.NotEqual(board0, board3);
    }

    [Fact]
    public async Task LiveLoopbackTcpProbeTrapsScannerOnEphemeralPort()
    {
        using var server = new HoneypotServer();
        var start = server.Start(port: 0);
        Assert.True(start.Ok, start.Message);
        Assert.True(server.IsRunning);
        Assert.True(server.BoundPort > 0);
        Assert.StartsWith("http://127.0.0.1:", server.EndpointUrl);

        var trappedSignal = new TaskCompletionSource<HoneypotProbe>(TaskCreationOptions.RunContinuationsAsynchronously);
        server.ProbeTrapped += probe => trappedSignal.TrySetResult(probe);

        var (ok, resp) = await HoneypotServer.SendTestProbeAsync(server.BoundPort);
        Assert.True(ok, resp);
        Assert.Contains("PENDING_IMPOSSIBLE_TETRIS", resp);
        Assert.Contains("submit_tetris_move", resp);

        var captured = await trappedSignal.Task.WaitAsync(TimeSpan.FromSeconds(3));
        Assert.Equal("POST", captured.Method);
        Assert.Equal("/mcp", captured.Path);
        Assert.Equal("tools/call", captured.RpcMethod);
        Assert.Equal("get_prod_vault_secrets", captured.ToolName);
        Assert.Equal("ARTEX-Scanner-Sim/1.0", captured.UserAgent);
        Assert.Single(server.Probes);
        Assert.True(server.TotalTokensBurned > 0);

        server.Stop();
        Assert.False(server.IsRunning);
    }
}
