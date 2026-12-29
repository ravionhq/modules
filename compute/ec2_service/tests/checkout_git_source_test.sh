#!/usr/bin/env bash
# Runtime regression test for templates/checkout_git_source.sh.tpl:
# - Git credentials must only be sent to the source repository's origin
#   (never to a third-party submodule host returning HTTP 401).
# - Private submodules on the same origin must still authenticate and clone.
# - Cleanup must unset credential variables/functions without disturbing
#   GIT_CONFIG_GLOBAL.
#
# Usage: tests/checkout_git_source_test.sh
set -euo pipefail

MODULE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

python3 - "$MODULE_DIR/templates/checkout_git_source.sh.tpl" "$WORK_DIR" <<'PY'
import base64
import http.server
import os
import socketserver
import stat
import subprocess
import sys
import threading
from pathlib import Path

template_path = Path(sys.argv[1])
work_dir = Path(sys.argv[2])

EXPECTED_USER = "x-access-token"
EXPECTED_PASS = "ghs_secret_source_token"
EXPECTED_AUTH = "Basic " + base64.b64encode(f"{EXPECTED_USER}:{EXPECTED_PASS}".encode()).decode()


class ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


def git(cwd: Path, *args: str) -> str:
    env = os.environ.copy()
    env.update(
        {
            "GIT_AUTHOR_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.com",
            "GIT_COMMITTER_NAME": "Test",
            "GIT_COMMITTER_EMAIL": "test@example.com",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
        }
    )
    res = subprocess.run(
        ["git", *args],
        cwd=str(cwd),
        env=env,
        check=True,
        capture_output=True,
        text=True,
    )
    return res.stdout.strip()


def make_dumb_http_server(root_dir: Path, require_auth: bool):
    received_auth: list[tuple[str, str | None]] = []

    class Handler(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=str(root_dir), **kwargs)

        def do_GET(self):
            auth = self.headers.get("Authorization")
            received_auth.append((self.path, auth))
            if require_auth and auth != EXPECTED_AUTH:
                self.send_response(401)
                self.send_header("WWW-Authenticate", 'Basic realm="git"')
                self.end_headers()
                return
            super().do_GET()

        def log_message(self, *args):
            pass

    srv = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, srv.server_address[1], received_auth


def make_always_401_server():
    received_auth: list[tuple[str, str | None]] = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            received_auth.append((self.path, self.headers.get("Authorization")))
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="evil"')
            self.end_headers()

        def log_message(self, *args):
            pass

    srv = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, srv.server_address[1], received_auth


def build_bare_repo(bare_dir: Path, populate_fn):
    bare_dir.mkdir(parents=True, exist_ok=True)
    git(bare_dir, "init", "--bare", "-q", "-b", "main")
    src_dir = work_dir / f"src-{bare_dir.name}"
    src_dir.mkdir(parents=True, exist_ok=True)
    git(src_dir, "init", "-q", "-b", "main")
    populate_fn(src_dir)
    git(src_dir, "commit", "-q", "-m", "initial")
    git(src_dir, "remote", "add", "origin", str(bare_dir))
    git(src_dir, "push", "-q", "origin", "main")
    git(bare_dir, "update-server-info")


def render_script(
    source_repo: str,
    source_root: Path,
    working_dir_file: Path,
    source_branch: str = "main",
    source_ref: str = "",
) -> Path:
    text = template_path.read_text()
    replacements = {
        "{{ sourceRepo }}": source_repo,
        "{{ sourceBranch }}": source_branch,
        "{{ sourceRef }}": source_ref,
        "{{ sourceBasePath }}": ".",
        "{{ gitTokenParameterName }}": "/ravion/git-tokens/ec2/test",
        "${name}": "test-svc",
        "${region}": "us-east-1",
        "${source_working_directory_path}": str(working_dir_file),
        "$${": "${",
    }
    for k, v in replacements.items():
        text = text.replace(k, v)
    text = text.replace('SOURCE_ROOT="/srv/ravion/test-svc"', f'SOURCE_ROOT="{source_root}"')
    out_path = work_dir / f"checkout-{source_root.name}.sh"
    out_path.write_text("#!/usr/bin/env bash\nset -euo pipefail\nDEPLOY_ID=test1\n" + text + "\n")
    out_path.chmod(0o700)
    return out_path


# Fake aws CLI returning x-access-token:ghs_secret_source_token and recording calls
bin_dir = work_dir / "bin"
bin_dir.mkdir()
aws_calls_log = work_dir / "aws-calls.log"
aws_stub = bin_dir / "aws"
aws_stub.write_text(
    f"#!/usr/bin/env bash\nprintf '%s\\n' \"$*\" >> '{aws_calls_log}'\nprintf '%s\\n' '{EXPECTED_USER}:{EXPECTED_PASS}'\n"
)
aws_stub.chmod(0o755)

origin_root = work_dir / "origin-http"
origin_srv, origin_port, origin_reqs = make_dumb_http_server(origin_root, require_auth=True)
evil_srv, evil_port, evil_reqs = make_always_401_server()

try:
    # Build same-origin private submodule
    sub_bare = origin_root / "sub.git"
    def populate_sub(d: Path):
        (d / "sub.txt").write_text("from-private-submodule\n")
        git(d, "add", "sub.txt")
    build_bare_repo(sub_bare, populate_sub)
    sub_sha = git(sub_bare, "rev-parse", "main")

    # Case 1: main repo with same-origin private submodule -> succeeds and authenticates both
    app_same_bare = origin_root / "app-same.git"
    def populate_same(d: Path):
        (d / "hello.txt").write_text("hello\n")
        git(d, "add", "hello.txt")
        git(d, "config", "-f", str(d / ".gitmodules"), "submodule.sub.path", "sub")
        git(
            d,
            "config",
            "-f",
            str(d / ".gitmodules"),
            "submodule.sub.url",
            f"http://127.0.0.1:{origin_port}/sub.git",
        )
        git(d, "add", ".gitmodules")
        git(d, "update-index", "--add", "--cacheinfo", f"160000,{sub_sha},sub")

    build_bare_repo(app_same_bare, populate_same)

    user_gitconfig = work_dir / "user.gitconfig"
    user_gitconfig.write_text("[user]\n\tname = Preserved\n")

    env = os.environ.copy()
    env["PATH"] = f"{bin_dir}:{env['PATH']}"
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_CONFIG_GLOBAL"] = str(user_gitconfig)

    same_root = work_dir / "deploy-same"
    same_wd_file = work_dir / "same.wd"
    script_same = render_script(f"http://127.0.0.1:{origin_port}/app-same.git", same_root, same_wd_file)
    check_post_cleanup = (
        f'. "{script_same}"; '
        'test -z "${RVN_GIT_USERNAME:-}"; '
        'test -z "${RVN_GIT_PASSWORD:-}"; '
        'test -z "${RVN_GIT_CREDENTIAL_HELPER:-}"; '
        'test "${GIT_CONFIG_GLOBAL:-}" = "' + str(user_gitconfig) + '"; '
        '! declare -F rvn_git >/dev/null 2>&1'
    )
    res = subprocess.run(["bash", "-c", check_post_cleanup], env=env, capture_output=True, text=True)
    if res.returncode != 0:
        raise AssertionError(f"Case 1 failed:\nstdout={res.stdout}\nstderr={res.stderr}")
    assert (same_root / "source" / "sub" / "sub.txt").read_text() == "from-private-submodule\n"
    assert any(p.startswith("/sub.git/") and a == EXPECTED_AUTH for p, a in origin_reqs), origin_reqs

    # Case 2: main repo with cross-host submodule returning 401 -> must fail and NEVER send Authorization
    app_cross_bare = origin_root / "app-cross.git"
    def populate_cross(d: Path):
        (d / "hello.txt").write_text("hello\n")
        git(d, "add", "hello.txt")
        git(d, "config", "-f", str(d / ".gitmodules"), "submodule.evil.path", "evil")
        git(
            d,
            "config",
            "-f",
            str(d / ".gitmodules"),
            "submodule.evil.url",
            f"http://127.0.0.1:{evil_port}/evil.git",
        )
        git(d, "add", ".gitmodules")
        git(
            d,
            "update-index",
            "--add",
            "--cacheinfo",
            "160000,1111111111111111111111111111111111111111,evil",
        )

    build_bare_repo(app_cross_bare, populate_cross)

    cross_root = work_dir / "deploy-cross"
    cross_wd_file = work_dir / "cross.wd"
    script_cross = render_script(f"http://127.0.0.1:{origin_port}/app-cross.git", cross_root, cross_wd_file)
    res_cross = subprocess.run(["bash", str(script_cross)], env=env, capture_output=True, text=True)
    assert res_cross.returncode != 0, "Expected cross-host 401 submodule checkout to fail"
    assert len(evil_reqs) > 0, "Expected git to contact cross-host submodule server"
    leaked = [(p, a) for p, a in evil_reqs if a is not None]
    assert not leaked, f"Credential leaked to third-party submodule host: {leaked}"

    # Case 3: malformed / non-HTTP(S) source URL fails closed before calling aws
    bad_root = work_dir / "deploy-bad"
    bad_wd_file = work_dir / "bad.wd"
    for bad_url in [
        "file:///etc/passwd",
        "https:///missing-host",
        "https://user@/repo.git",
        "https://user:pass@/repo.git",
        "git@:missing-host",
    ]:
        if aws_calls_log.exists():
            aws_calls_log.unlink()
        script_bad = render_script(bad_url, bad_root, bad_wd_file)
        res_bad = subprocess.run(["bash", str(script_bad)], env=env, capture_output=True, text=True)
        assert res_bad.returncode != 0, f"Expected bad URL {bad_url!r} to be rejected"
        assert not aws_calls_log.exists(), f"Expected bad URL {bad_url!r} to fail before calling aws ssm"

    print("PASS: checkout_git_source.sh.tpl scopes credentials to source origin")
finally:
    origin_srv.shutdown()
    evil_srv.shutdown()
PY
