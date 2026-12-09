import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class BundleTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="paravirtfix-test-")
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name) / "bundle with space ' and $dollar"
        self.base.mkdir()
        for name in ("launch_patched.sh", "restore_desktop.sh", "build.sh", "paravirtfix.m"):
            shutil.copy2(ROOT / name, self.base / name)
        self.home = Path(self.temp.name) / "home"
        self.home.mkdir()
        self.bin = Path(self.temp.name) / "bin"
        self.bin.mkdir()
        self.executable(self.bin / "uname", "printf 'Darwin\\n'\n")
        self.executable(self.bin / "pgrep", "printf '424242\\n'\n")
        self.executable(self.bin / "ps", 'printf "%s\\n" "$ROBLOX_TEST_EXE"\n')
        self.executable(self.bin / "lldb", "printf '[0] 0x1000 AppleParavirtGPUMetalIOGPUFamily\\n(lldb) memory write --size 4 0x236b8 0x340001a9\\n'\nexit 1\n")
        self.env = {
            **os.environ,
            "HOME": str(self.home),
            "PATH": str(self.bin) + os.pathsep + os.environ["PATH"],
            "ROBLOX_PATCH_WAIT_SECONDS": "2",
            "APP_PID_FILE": str(self.base / "app.pid"),
            "ROBLOX_TEST_EXE": str(self.base / "Roblox.app/Contents/MacOS/RobloxPlayer"),
            "BUILD_ARGS_FILE": str(self.base / "build-args.txt"),
        }
        self.env.pop("DYLD_INSERT_LIBRARIES", None)
        self.env.pop("ROBLOX_PATCH_LOG", None)
        self.addCleanup(self.stop_app)

    @staticmethod
    def executable(path, source):
        path.write_text("#!/bin/bash\n" + source)
        path.chmod(0o755)

    def stop_app(self):
        pid_file = self.base / "app.pid"
        if pid_file.exists():
            try:
                os.kill(int(pid_file.read_text()), signal.SIGTERM)
            except ProcessLookupError:
                pass

    def app(self, *, hook=True, pool=True):
        executable = self.base / "Roblox.app/Contents/MacOS/RobloxPlayer"
        executable.parent.mkdir(parents=True)
        source = 'echo $$ > "$APP_PID_FILE"\n'
        source += 'printf "%s\\n" "$DYLD_INSERT_LIBRARIES" > "${APP_PID_FILE}.dylibs"\n'
        source += 'printf "%s\\n" "$@" > "${APP_PID_FILE}.args"\n'
        if pool:
            source += 'printf "pid=%s command_pool bytes=%s original=131072 session=%s initialized=1\\n" "$$" "$ROBLOX_PATCH_POOL_BYTES" "$ROBLOX_PATCH_SESSION" >> "$ROBLOX_PATCH_LOG"\n'
        if hook:
            source += 'printf "pid=%s swizzled endCurrentChunk session=%s orig=fixture\\n" "$$" "$ROBLOX_PATCH_SESSION" >> "$ROBLOX_PATCH_LOG"\n'
        else:
            source += 'printf "pid=%s swizzled endCurrentChunk orig=stale\\n" "$$" >> "$ROBLOX_PATCH_LOG"\n'
        source += "exec sleep 30\n"
        self.executable(executable, source)
        (self.base / "libparavirtfix.dylib").write_bytes(b"test fixture")

    def run_script(self, name, *args):
        return subprocess.run(
            ["bash", str(self.base / name), *args],
            cwd=self.home,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=8,
        )

    def test_launcher_uses_bundle_paths_and_forwards_arguments(self):
        self.app()
        self.env["DYLD_INSERT_LIBRARIES"] = "/tmp/existing.dylib"
        result = self.run_script("launch_patched.sh", "roblox://test?value=a b")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        pid = self.base / "app.pid"
        self.assertEqual(Path(str(pid) + ".dylibs").read_text().strip(),
                         str(self.base / "libparavirtfix.dylib") + ":/tmp/existing.dylib")
        self.assertEqual(Path(str(pid) + ".args").read_text().strip(), "roblox://test?value=a b")

    def build_tools(self):
        self.executable(self.bin / "xcrun", '''printf '%s\\n' "$@" > "$BUILD_ARGS_FILE"
while [ "$#" -gt 0 ]; do
  if [ "$1" = -o ]; then shift; printf 'new build' > "$1"; break; fi
  shift
done
''')
        self.executable(self.bin / "codesign", "exit 0\n")
        self.executable(self.bin / "lipo", "printf 'arm64 arm64e\\n'\n")

    def test_build_requests_both_architectures(self):
        self.build_tools()
        result = self.run_script("build.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        args = (self.base / "build-args.txt").read_text().splitlines()
        self.assertEqual(args[:5], ["clang", "-arch", "arm64", "-arch", "arm64e"])
        self.assertEqual((self.base / "libparavirtfix.dylib").read_text(), "new build")
        self.assertEqual(list(self.base.glob(".paravirtfix-build.*")), [])

    def test_build_failure_preserves_previous_dylib(self):
        self.build_tools()
        previous = self.base / "libparavirtfix.dylib"
        previous.write_bytes(b"previous build")
        self.executable(self.bin / "codesign", "exit 2\n")
        result = self.run_script("build.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(previous.read_bytes(), b"previous build")
        self.assertEqual(list(self.base.glob(".paravirtfix-build.*")), [])

    def test_build_rejects_non_macos(self):
        self.executable(self.bin / "uname", "printf 'Linux\\n'\n")
        result = self.run_script("build.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("macOS", result.stdout + result.stderr)

    def test_build_rejects_missing_helper_architecture(self):
        self.build_tools()
        previous = self.base / "libparavirtfix.dylib"
        previous.write_bytes(b"previous build")
        self.executable(self.bin / "lipo", "printf 'arm64\\n'\n")
        result = self.run_script("build.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing arm64e", result.stderr)
        self.assertEqual(previous.read_bytes(), b"previous build")

    def test_launcher_rejects_missing_app(self):
        result = self.run_script("launch_patched.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("RobloxPlayer", result.stdout + result.stderr)

    def test_launcher_checks_confirmation_at_timeout_boundary(self):
        self.app()
        self.env["ROBLOX_PATCH_WAIT_SECONDS"] = "1"
        result = self.run_script("launch_patched.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_launcher_follows_updater_relaunch(self):
        self.app()
        app = self.base / "Roblox.app/Contents/MacOS/RobloxPlayer"
        helper = self.base / "RobloxPlayer.relaunched"
        shutil.copy2(app, helper)
        self.executable(app, '/bin/bash "${APP_PID_FILE%/*}/RobloxPlayer.relaunched" &\nexit 0\n')
        result = self.run_script("launch_patched.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_launcher_rejects_confirmation_from_wrong_executable(self):
        self.app()
        self.env["ROBLOX_TEST_EXE"] = "/tmp/not-the-copied-client"
        self.env["ROBLOX_PATCH_WAIT_SECONDS"] = "1"
        result = self.run_script("launch_patched.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not confirmed", result.stdout + result.stderr)

    def test_launcher_reports_early_exit_status(self):
        self.app()
        self.executable(self.base / "Roblox.app/Contents/MacOS/RobloxPlayer", "exit 7\n")
        result = self.run_script("launch_patched.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("status 7", result.stdout + result.stderr)

    def test_launcher_rejects_missing_dylib(self):
        self.app()
        (self.base / "libparavirtfix.dylib").unlink()
        result = self.run_script("launch_patched.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("libparavirtfix.dylib", result.stdout + result.stderr)
        self.assertFalse((self.base / "app.pid").exists())

    def test_launcher_requires_pool_configuration_confirmation(self):
        self.app(pool=False)
        self.env["ROBLOX_PATCH_WAIT_SECONDS"] = "1"
        result = self.run_script("launch_patched.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not confirmed", result.stdout + result.stderr)

    def test_launcher_rejects_untested_pool_size(self):
        self.app()
        self.env["ROBLOX_PATCH_POOL_BYTES"] = "262144"
        result = self.run_script("launch_patched.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ROBLOX_PATCH_POOL_BYTES", result.stderr)
        self.assertFalse((self.base / "app.pid").exists())

    def test_launcher_requires_current_process_hook_confirmation(self):
        self.app(hook=False)
        (self.base / "inject.log").write_text("pid=1 swizzled endCurrentChunk orig=stale\n")
        self.env["ROBLOX_PATCH_WAIT_SECONDS"] = "1"
        result = self.run_script("launch_patched.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not confirmed", result.stdout + result.stderr)

    def test_launcher_rejects_non_macos(self):
        self.app()
        self.executable(self.bin / "uname", "printf 'Linux\\n'\n")
        result = self.run_script("launch_patched.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("macOS", result.stdout + result.stderr)
        self.assertFalse((self.base / "app.pid").exists())

    def test_desktop_launcher_quotes_bundle_path_and_forwards_arguments(self):
        self.app()
        result = self.run_script("restore_desktop.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        command = self.home / "Desktop/Launch Patched Roblox.command"
        self.assertTrue(os.access(command, os.X_OK))
        result = subprocess.run([str(command), "roblox://test"], env=self.env,
                                capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.base / "app.pid.args").read_text().strip(), "roblox://test")
        link = self.home / "Desktop/RobloxPatched/Roblox.app"
        self.assertEqual(link.resolve(), self.base / "Roblox.app")

    def test_desktop_restore_does_not_nest_symlinks_on_repeated_runs(self):
        self.app()
        for _ in range(2):
            result = self.run_script("restore_desktop.sh")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.base / "Roblox.app/Roblox.app").exists())

    def test_desktop_restore_rejects_real_directory_collision(self):
        self.app()
        collision = self.home / "Desktop/RobloxPatched/Roblox.app"
        collision.mkdir(parents=True)
        (collision / "keep.txt").write_text("keep")
        result = self.run_script("restore_desktop.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((collision / "keep.txt").read_text(), "keep")


class NativeTests(unittest.TestCase):
    def test_hook_and_thread_lifecycle(self):
        with tempfile.TemporaryDirectory(prefix="paravirtfix-native-") as temp:
            binary = str(Path(temp) / "paravirtfix-test")
            compile_result = subprocess.run(
                ["cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-Wno-deprecated",
                 "-pthread", "-I" + str(ROOT / "tests/native"),
                 str(ROOT / "tests/native/paravirtfix_test.c"), "-o", binary],
                capture_output=True, text=True, timeout=20,
            )
            self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
            result = subprocess.run([binary], capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
