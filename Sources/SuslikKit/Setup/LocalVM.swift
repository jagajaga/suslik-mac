import Foundation

// feature: setup.local_mac

public enum VMState: Sendable, Equatable { case missing, stopped, running }

/// Suslik's Linux VM: one Colima profile, driven through the pinned `colima` the app installed.
/// No secret ever goes into an argument list: files are written, and scripts run, with the data on stdin.
public struct LocalVM: Sendable {
  let runtime: Runtime
  let runner: CommandRunner
  public let profile: String
  /// The only host directory the VM sees (Colima's `--mount` replaces its default of mounting `~`).
  let shareDir: URL

  public init(runtime: Runtime, runner: CommandRunner, profile: String = "suslik", shareDir: URL? = nil) {
    self.runtime = runtime; self.runner = runner; self.profile = profile
    self.shareDir = shareDir ?? runtime.root.deletingLastPathComponent().appendingPathComponent("vm-share", isDirectory: true)
  }

  func colima(_ args: [String], stdin: Data? = nil,
              onLine: @escaping @Sendable (String) -> Void = { _ in }) async throws -> CommandResult {
    try await runner.run(["colima"] + args, stdin: stdin, env: runtime.env, onLine: onLine)
  }

  public func state() async -> VMState { (try? await checkedState()) ?? .missing }

  /// Like `state()`, but a `colima list` that fails (cannot run, non-zero exit) throws instead of reading as missing.
  public func checkedState() async throws -> VMState {
    let r = try await colima(["list", "--json"])
    guard r.status == 0 else { throw CommandError(message: String(localized: "The Linux system could not be checked."), tail: r.tail) }
    for line in r.tail {
      guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
            obj["name"] as? String == profile else { continue }
      return (obj["status"] as? String)?.lowercased() == "running" ? .running : .stopped
    }
    return .missing
  }

  public func start() async throws {
    let args: [String]
    if await state() == .missing {
      try FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)
      args = ["start", profile, "--runtime", "docker", "--vm-type", "vz", "--cpu", "2", "--memory", "4", "--disk", "60",
              "--mount", "\(shareDir.path):w"]
    } else {
      args = ["start", profile]
    }
    let r = try await colima(args)
    guard r.status == 0 else { throw CommandError(message: String(localized: "The Linux system did not start."), tail: r.tail) }
  }

  public func stop() async throws {
    let r = try await colima(["stop", profile])
    guard r.status == 0 else { throw CommandError(message: String(localized: "The Linux system did not stop."), tail: r.tail) }
  }

  public func delete() async throws {
    let r = try await colima(["delete", profile, "--force"])
    guard r.status == 0 else {
      throw CommandError(message: String(localized: "The Linux system could not be removed."), tail: r.tail)
    }
  }

  /// Runs `script` as root in the VM: the script travels on stdin, never in argv.
  @discardableResult
  public func root(_ script: String, onLine: @escaping @Sendable (String) -> Void = { _ in }) async throws -> CommandResult {
    try await colima(["ssh", "-p", profile, "--", "sudo", "bash", "-s"], stdin: Data(script.utf8), onLine: onLine)
  }

  /// Whether systemd [unit] is active in the VM (`systemctl is-active`); a VM that cannot be reached throws.
  public func unitActive(_ unit: String) async throws -> Bool {
    let r = try await root(Self.unitActiveScript(unit))
    return r.status == 0
  }

  static func unitActiveScript(_ unit: String) -> String { "systemctl is-active --quiet \(VMScripts.shellQuote(unit))" }

  /// Stops systemd [unit] in the VM and waits until it has stopped.
  public func stopUnit(_ unit: String) async throws {
    let r = try await root(Self.stopUnitScript(unit))
    guard r.status == 0 else { throw CommandError(message: String(localized: "An earlier setup in the Linux system could not be stopped."), tail: r.tail) }
  }

  static func stopUnitScript(_ unit: String) -> String { "systemctl stop \(VMScripts.shellQuote(unit))" }

  /// Writes `data` to `path` in the VM (parents created) with `mode`; the data goes on stdin.
  public func write(_ data: Data, to path: String, mode: String) async throws {
    let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789/._-")
    guard path.hasPrefix("/"), path.allSatisfy({ safe.contains($0) }), mode.count <= 4, mode.allSatisfy(\.isNumber) else {
      throw CommandError(message: String(localized: "Refusing an unsafe path in the Linux system."))
    }
    let r = try await colima(["ssh", "-p", profile, "--", "sudo", "install", "-D", "-m", mode, "/dev/stdin", path], stdin: data)
    guard r.status == 0 else { throw CommandError(message: String(localized: "Could not write a file in the Linux system."), tail: r.tail) }
  }
}

/// Scripts the app runs in the VM. Plain bash (the Mac checks them with its bash 3.2).
public enum VMScripts {
  /// A 2 GB swap file in a VM that has no swap: the VM has 4 GB, the stack's first answer takes about 3.1 GB, and
  /// without swap a peak has the kernel kill the embedder (and OpenClaw) instead of slowing down. The server's
  /// setup.sh does the same on a Linux machine, but the Mac runs setup_boot.py directly. In /etc/fstab, so it is
  /// back after the VM restarts; idempotent; never a failure of setup. The paths can be overridden for tests.
  public static let swap = #"""
  suslik_swap() {
    meminfo=${SUSLIK_MEMINFO:-/proc/meminfo}
    fstab=${SUSLIK_FSTAB:-/etc/fstab}
    file=${SUSLIK_SWAPFILE:-/suslik.swap}
    swap_kb=$(awk '/^SwapTotal:/ {print $2}' "$meminfo" 2>/dev/null) || swap_kb=0
    if [ "${swap_kb:-0}" -gt 0 ]; then
      echo "swap: $((swap_kb / 1024)) MB"
      return 0
    fi
    if ! { [ -s "$file" ] && swapon "$file" 2>/dev/null; }; then
      rm -f "$file"
      free_kb=$(df -Pk "$(dirname "$file")" 2>/dev/null | awk 'NR == 2 {print $4}') || free_kb=0
      if [ "${free_kb:-0}" -lt 4000000 ]; then
        echo "No swap file: under 4 GB free in the Linux system"
        return 0
      fi
      if ! { { fallocate -l 2G "$file" || dd if=/dev/zero of="$file" bs=1M count=2048 status=none; } &&
             chmod 600 "$file" && mkswap "$file" >/dev/null && swapon "$file"; }; then
        echo "Could not add the swap file; going on without it"
        rm -f "$file"
        return 0
      fi
    fi
    grep -qs "^$file " "$fstab" || echo "$file none swap sw 0 0" >>"$fstab" || echo "Could not add the swap file to $fstab"
    echo "swap: 2 GB ($file)"
  }
  suslik_swap
  """#

  public static let prepare = "set -eu\n" + swap + "\n" + #"""
  export DEBIAN_FRONTEND=noninteractive
  need=""
  command -v python3 >/dev/null 2>&1 || need="$need python3"
  command -v git >/dev/null 2>&1 || need="$need git"
  command -v curl >/dev/null 2>&1 || need="$need curl"
  docker compose version >/dev/null 2>&1 || need="$need docker-compose-v2"
  if [ -n "$need" ]; then
    apt-get update -qq </dev/null
    apt-get install -y -qq $need </dev/null
  fi
  v=$(docker compose version --short 2>/dev/null | sed 's/^v//') || v=""
  major=${v%%.*}
  rest=${v#*.}
  minor=${rest%%.*}
  case "$major$minor" in ''|*[!0-9]*) echo "docker compose is missing" >&2; exit 1;; esac
  if [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 20 ]; }; then
    echo "docker compose $v is older than 2.20" >&2
    exit 1
  fi
  echo "docker compose $v"
  """#

  /// Latest `jagajaga/suslik` release into /opt/suslik, checked against its SHA256SUMS.
  /// With a token file (pre-release period) the GitHub API serves the assets; the token goes to curl through a
  /// config read from a process substitution, so it is in no argument list.
  public static func fetch(tokenFile: String?, tag: String? = nil) -> String {
    let tf = tokenFile.map(shellQuote) ?? "''"
    let tg = tag.map(shellQuote) ?? "''"
    return #"""
    set -euo pipefail
    repo=jagajaga/suslik
    tokenfile=\#(tf)
    tag=\#(tg)
    work=""
    trap 'rm -rf "${work:-}"; [ -z "$tokenfile" ] || rm -f "$tokenfile"' EXIT
    case "$tag" in *[!A-Za-z0-9._-]*) echo "unexpected characters in the release tag" >&2; exit 1;; esac
    work=$(mktemp -d)
    cd "$work"
    if [ -n "$tokenfile" ] && [ -s "$tokenfile" ]; then
      tok=$(cat "$tokenfile")
      case "$tok" in ''|*[!A-Za-z0-9_-]*) echo "the fetch token has unexpected characters" >&2; exit 1;; esac
      gh() { curl -fsSL --retry 3 -K <(printf 'header = "Authorization: Bearer %s"\n' "$tok") "$@"; }
      if [ -n "$tag" ]; then rel="tags/$tag"; else rel=latest; fi
      gh -H "Accept: application/vnd.github+json" -o release.json "https://api.github.com/repos/$repo/releases/$rel"
      tag=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["tag_name"])' release.json)
      version=${tag#v}
      asset_id() { python3 -I -c 'import json,sys; print(next(a["id"] for a in json.load(open(sys.argv[1]))["assets"] if a["name"] == sys.argv[2]))' release.json "$1"; }
      for f in "suslik-$version.tar.gz" SHA256SUMS; do
        id=$(asset_id "$f") || { echo "release $tag has no $f" >&2; exit 1; }
        gh -H "Accept: application/octet-stream" -o "$f" "https://api.github.com/repos/$repo/releases/assets/$id"
      done
    else
      if [ -z "$tag" ]; then
        tag=$(curl -fsSL --retry 3 -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest")
        tag=${tag##*/}
      fi
      version=${tag#v}
      for f in "suslik-$version.tar.gz" SHA256SUMS; do
        curl -fsSL --retry 3 -o "$f" "https://github.com/$repo/releases/download/$tag/$f"
      done
    fi
    grep -F " suslik-$version.tar.gz" SHA256SUMS | sed 's/ \*/  /' > check.sums
    [ -s check.sums ] || { echo "SHA256SUMS does not list suslik-$version.tar.gz" >&2; exit 1; }
    sha256sum -c check.sums
    mkdir x
    tar -xzf "suslik-$version.tar.gz" -C x
    src=x
    if [ "$(ls -A x | wc -l)" -eq 1 ] && [ -d "x/$(ls -A x)" ]; then src="x/$(ls -A x)"; fi
    rm -rf /opt/suslik.new
    mkdir -p /opt/suslik.new
    cp -a "$src"/. /opt/suslik.new/
    rm -rf /opt/suslik
    mv /opt/suslik.new /opt/suslik
    echo "suslik $version"
    """#
  }

  /// Contract §2: the answers are already in /etc/suslik/answers.env and the code in /root/.suslik-setup-code.
  public static let install = #"""
  set -eu
  [ -s /root/.suslik-setup-code ] || { echo "the setup code file is missing" >&2; exit 1; }
  if systemctl is-active --quiet suslik-setup; then exit 0; fi
  systemctl reset-failed suslik-setup 2>/dev/null || true
  systemd-run --unit=suslik-setup --collect python3 /opt/suslik/scripts/setup_boot.py --state /var/lib/suslik-setup --code-file /root/.suslik-setup-code
  """#

  static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
