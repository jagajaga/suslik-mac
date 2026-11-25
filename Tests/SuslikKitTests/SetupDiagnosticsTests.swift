import Foundation
import Testing
@testable import SuslikKit

@Suite struct SetupDiagnosticsTests {
  @Test func everySecretValueIsReplaced() {
    let totp = "otpauth://totp/Suslik:e2e?secret=JBSWY3DPEHPK3PXP&issuer=Suslik"
    let secrets = ["setup-code-123456", "PAIR-9876", "hunter2-owner-pw", totp, "devtok_abcdef0123456789", "a"]
    let text = """
    code setup-code-123456 pair PAIR-9876 password hunter2-owner-pw
    uri \(totp) and the bare secret JBSWY3DPEHPK3PXP
    token devtok_abcdef0123456789 and a short value a
    """
    let out = SetupDiagnostics.redact(text, secrets: secrets)
    for s in secrets.dropLast() + ["JBSWY3DPEHPK3PXP"] { #expect(!out.contains(s), "\(s) is still in the output") }
    #expect(out.contains("short value a"), "values under 4 characters are not secrets worth erasing everywhere")
  }

  @Test func keyShapedStringsAreMasked() {
    let text = """
    anthropic sk-ant-api03-AbCdEf_0123456789-xyz used
    tailscale tskey-auth-kXyZ123CNTRL-abcdef
    Authorization: Bearer abc.def-ghi_0123456789
    env ANTHROPIC_API_KEY=whatever-it-is OPENCLAW_GATEWAY_TOKEN=t0ken99 PATH=/usr/bin
    {"apiKey": "plain-value-here", "botToken":"x1y2z3", "model": "anthropic/claude"}
    """
    let out = SetupDiagnostics.redact(text, secrets: [])
    for leak in ["AbCdEf_0123456789", "kXyZ123CNTRL", "abc.def-ghi_0123456789", "whatever-it-is", "t0ken99",
                 "plain-value-here", "x1y2z3"] {
      #expect(!out.contains(leak), "\(leak) is still in the output")
    }
    for kept in ["PATH=/usr/bin", "\"model\": \"anthropic/claude\"", "sk-***", "tskey-***"] {
      #expect(out.contains(kept), "\(kept) should be kept")
    }
  }

  @Test func theScriptBoundsEveryCommandAndNamesTheThreeContainers() {
    let s = SetupDiagnostics.script(lines: 250)
    for c in ["suslik-gateway", "openclaw-gateway", "graphiti-mcp", "journalctl -u suslik-setup", "docker ps -a", "openclaw.json"] {
      #expect(s.contains(c))
    }
    #expect(s.contains("n=250"))
    for line in s.split(separator: "\n") where line.contains("docker logs") || line.contains("journalctl") {
      if line.trimmingCharacters(in: .whitespaces).hasPrefix("echo") { continue }
      #expect(line.contains("timeout "), "unbounded: \(line)")
    }
    // The heredoc's end marker must start its line, or bash reads to the end of the script.
    #expect(s.split(separator: "\n").contains("PY"))
  }

  @Test func theGatewaysErrorBubbleIsNotAReply() {
    #expect(SetupDiagnostics.botError("⚠️ The AI service needs a short break. Please try again in a few minutes.")
            == "The AI service needs a short break. Please try again in a few minutes.")
    #expect(SetupDiagnostics.botError("  ⚠ quota") == "quota")
    #expect(SetupDiagnostics.botError("OK") == nil)
    #expect(SetupDiagnostics.botError("OK ⚠️ later") == nil)
  }

  @Test func theScriptLooksForRestartsAndOOMKills() {
    let s = SetupDiagnostics.script()
    #expect(s.contains("oomkilled={{.State.OOMKilled}}") && s.contains("restarts={{.RestartCount}}"))
    #expect(s.contains("dmesg") && s.contains("free -m"))
  }
}
