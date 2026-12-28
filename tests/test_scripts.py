import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ConvenienceScriptsTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="aeris-script-tests-", dir=ROOT)
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        for name in (".env.example", "compose.yaml", "compose.local.yaml", "compose.hosting.yaml",
                     "setup.sh", "start.sh", "stop.sh"):
            shutil.copy2(ROOT / name, self.root / name)
        shutil.copytree(ROOT / "scripts", self.root / "scripts")
        shutil.copytree(ROOT / "analytics-proxy", self.root / "analytics-proxy")
        binary = self.root / "bin"
        binary.mkdir()
        docker = binary / "docker"
        docker.write_text("""#!/usr/bin/env python3
import json
import os
import subprocess
import sys

args = sys.argv[1:]
with open(os.environ["DOCKER_TEST_LOG"], "a") as log:
    log.write(json.dumps(args) + "\\n")
if "config" in args or args == ["compose", "version"]:
    if os.environ.get("DOCKER_FAIL_ON") == "validate" and "--quiet" in args:
        print("Simulated configuration validation failure", file=sys.stderr)
        sys.exit(42)
    if os.environ.get("DOCKER_REQUIRE_SERVICE_ENV") and "--quiet" in args:
        env_file = os.environ.get("AERIS_COMPOSE_ENV_FILE", os.path.join(
            args[args.index("--project-directory") + 1], ".env"))
        if not os.path.isfile(env_file):
            print("Service env_file is missing", file=sys.stderr)
            sys.exit(42)
        args.remove("--no-env-resolution")
    sys.exit(subprocess.call([os.environ["REAL_DOCKER"], *args]))
if os.environ.get("DOCKER_FAIL_ON") == "migration" and "migrate" in args:
    print("Simulated migration failure", file=sys.stderr)
    sys.exit(42)
if "up" in args and "--wait" in args and args[-1] not in ("database", "portal", "analytics-proxy"):
    print("Background service has no healthcheck configured", file=sys.stderr)
    sys.exit(42)
if "ps" in args and "--quiet" in args:
    print(args[-1] + "-container")
if args[:2] == ["inspect", "--format"]:
    failed = os.environ.get("DOCKER_FAIL_ON") == "scheduler-exited" and args[-1] == "scheduler-container"
    print("exited" if failed else "running")
# Runtime commands are recorded, never sent to Docker.
""")
        docker.chmod(0o755)
        self.env = {
            key: value for key, value in os.environ.items()
            if not key.startswith(("AERIS_", "APP_", "DB_", "MARIADB_", "COMPOSE_"))
        }
        self.env.update({
            "PATH": f"{binary}:{os.environ['PATH']}",
            "REAL_DOCKER": shutil.which("docker"),
            "DOCKER_TEST_LOG": str(self.root / "docker.log"),
        })

    def run_script(self, name, answers=None, arguments=(), success=True, extra_env=None):
        result = subprocess.run(
            ["bash", str(self.root / name), *arguments],
            input="\n".join(answers) + "\n" if answers is not None else "",
            text=True, capture_output=True, cwd="/",
            env={**self.env, **(extra_env or {})},
        )
        if success:
            self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        else:
            self.assertNotEqual(0, result.returncode, result.stdout + result.stderr)
        return result

    def setup_answers(self, **overrides):
        names = ["mode", "title", "url", "image", "bind", "http", "https", "analytics"]
        if overrides.get("analytics") == "true":
            names += ["analytics_url", "analytics_port"]
        names += ["save", "start"]
        answers = []
        for name in names:
            value = overrides.get(name, "false" if name == "start" else "")
            answers.extend(value if isinstance(value, list) else [value])
        return answers

    def settings(self):
        result = subprocess.run(
            ["docker", "compose", "--project-directory", str(self.root),
             "--env-file", str(self.root / ".env"), "-f", "-", "config", "--environment"],
            input="services:\n  settings:\n    image: scratch\n",
            text=True, capture_output=True, env=self.env, check=True,
        )
        return dict(line.split("=", 1) for line in result.stdout.splitlines() if "=" in line)

    def runtime_calls(self):
        return [
            args for args in map(json.loads, (self.root / "docker.log").read_text().splitlines())
            if "config" not in args and args != ["compose", "version"]
        ]

    def test_setup_defaults_generate_private_credentials_without_starting(self):
        result = self.run_script("setup.sh", self.setup_answers(),
                                 extra_env={"DOCKER_REQUIRE_SERVICE_ENV": "true"})
        settings = self.settings()
        self.assertEqual("hosting", settings["AERIS_COMPOSE_MODE"])
        self.assertNotIn("AERIS_ORGANIZATIONS_ENABLED", settings)
        self.assertNotIn("AERIS_LOCAL_SITE_CREATION_ENABLED", settings)
        self.assertEqual(32, len(base64.b64decode(settings["APP_KEY"].removeprefix("base64:"))))
        self.assertNotEqual(settings["DB_PASSWORD"], settings["MARIADB_ROOT_PASSWORD"])
        self.assertEqual(0o600, (self.root / ".env").stat().st_mode & 0o777)
        for key in ("APP_KEY", "DB_PASSWORD", "MARIADB_ROOT_PASSWORD"):
            self.assertNotIn(settings[key], result.stdout + result.stderr)
        self.assertEqual([], self.runtime_calls())

    def test_analytics_is_disabled_by_default_but_its_secrets_are_generated(self):
        self.run_script("setup.sh", self.setup_answers())
        settings = self.settings()
        self.assertEqual("false", settings["AERIS_ANALYTICS_ENABLED"])
        self.assertEqual("", settings["AERIS_ANALYTICS_URL"])
        secrets = [settings[key] for key in ("ANALYTICS_DB_PASSWORD", "ANALYTICS_APP_SECRET", "AERIS_ANALYTICS_PASSWORD")]
        self.assertEqual(3, len(set(secrets)))
        self.assertTrue(all(len(secret) == 64 for secret in secrets))
        self.run_script("start.sh")
        for call in self.runtime_calls():
            self.assertNotIn("analytics-proxy", call)
            self.assertNotIn("--profile", call)

    def test_enabling_analytics_validates_hostname_and_starts_the_profile(self):
        result = self.run_script("setup.sh", self.setup_answers(
            url="https://portal.example.com", analytics="true",
            analytics_url=["http://analytics.example.com", "https://analytics.example.com:8443",
                           "https://203.0.113.10", "https://PORTAL.example.com", "https://analytics.example.com/"],
            analytics_port=["8080", "8090"],
            start="true",
        ))
        self.assertEqual(4, result.stdout.count("Enter an HTTPS hostname without a port or path"))
        self.assertIn("The analytics port must differ", result.stdout)
        settings = self.settings()
        self.assertEqual("true", settings["AERIS_ANALYTICS_ENABLED"])
        self.assertEqual("https://analytics.example.com", settings["AERIS_ANALYTICS_PUBLIC_URL"])
        self.assertEqual("http://analytics:3000", settings["AERIS_ANALYTICS_URL"])
        self.assertEqual("8090", settings["AERIS_ANALYTICS_PORT"])
        for key in ("ANALYTICS_DB_PASSWORD", "ANALYTICS_APP_SECRET", "AERIS_ANALYTICS_PASSWORD"):
            self.assertNotIn(settings[key], result.stdout + result.stderr)
        calls = self.runtime_calls()
        self.assertEqual(["up", "-d", "--wait", "portal"], calls[3][-4:])
        self.assertEqual(["up", "-d", "--wait", "analytics-proxy"], calls[4][-4:])
        for call in calls[1:]:
            if call[0] == "compose":
                self.assertIn("analytics", call[call.index("--profile") + 1:call.index("--profile") + 2])
        self.assertIn("Analytics is served on port 8090 for https://analytics.example.com", result.stdout)
        original = self.settings()
        self.run_script("setup.sh", self.setup_answers(analytics="false"))
        updated = self.settings()
        self.assertEqual("", updated["AERIS_ANALYTICS_URL"])
        for key in ("ANALYTICS_DB_PASSWORD", "ANALYTICS_APP_SECRET", "AERIS_ANALYTICS_PASSWORD"):
            self.assertEqual(original[key], updated[key])
        self.run_script("stop.sh")
        self.assertEqual(["--profile", "analytics", "stop"], self.runtime_calls()[-1][-3:])

    def test_rerun_preserves_secrets_and_unrelated_settings_and_quotes_title(self):
        self.run_script("setup.sh", self.setup_answers())
        original = self.settings()
        with (self.root / ".env").open("a") as env_file:
            env_file.write('\nCUSTOM_SETTING="keep me"\n')
        marker = self.root / "must-not-execute"
        title = f"""Toby's "$5" \\\\ portal $(touch {marker})"""
        self.run_script("setup.sh", self.setup_answers(title=title))
        updated = self.settings()
        self.assertEqual(title, updated["AERIS_NAME"])
        self.assertEqual(title, updated["APP_NAME"])
        self.assertEqual(title, updated["MAIL_FROM_NAME"])
        self.assertEqual("keep me", updated["CUSTOM_SETTING"])
        self.assertFalse(marker.exists())
        for key in ("APP_KEY", "DB_PASSWORD", "MARIADB_ROOT_PASSWORD"):
            self.assertEqual(original[key], updated[key])

    def test_changing_mode_and_start_stop_use_saved_mode(self):
        self.run_script("setup.sh", self.setup_answers())
        self.run_script("setup.sh", self.setup_answers(mode="local", start="true"))
        self.assertEqual("local", self.settings()["AERIS_COMPOSE_MODE"])
        calls = self.runtime_calls()
        self.assertEqual(["info"], calls[0])
        self.assertEqual(["up", "-d", "--wait", "database"], calls[1][-4:])
        self.assertEqual(["run", "--rm", "portal", "php", "artisan", "migrate", "--force"], calls[2][-7:])
        self.assertEqual(["up", "-d", "--wait", "portal"], calls[3][-4:])
        self.assertEqual(["up", "-d", "queue", "bundle-builder", "scheduler"], calls[4][-5:])
        for call in calls[1:]:
            if call[0] != "compose":
                continue
            self.assertIn(str(self.root / "compose.local.yaml"), call)
        self.run_script("stop.sh")
        self.assertEqual("stop", self.runtime_calls()[-1][-1])
        previous_calls = len(self.runtime_calls())
        self.run_script("start.sh", arguments=("hosting",))
        for call in self.runtime_calls()[previous_calls:]:
            if call[0] == "compose":
                self.assertIn(str(self.root / "compose.hosting.yaml"), call)

    def test_cancel_eof_and_invalid_flags_do_not_change_configuration(self):
        self.run_script("setup.sh", answers=[], success=False)
        self.assertFalse((self.root / ".env").exists())
        self.run_script("setup.sh", self.setup_answers())
        original = (self.root / ".env").read_bytes()
        self.run_script("setup.sh", self.setup_answers(save="false")[:-1])
        self.assertEqual(original, (self.root / ".env").read_bytes())

    def test_validation_failure_preserves_existing_file_and_cleans_temporary_files(self):
        self.run_script("setup.sh", self.setup_answers())
        original = (self.root / ".env").read_bytes()
        self.run_script("setup.sh", self.setup_answers(title="Not saved"), success=False,
                        extra_env={"DOCKER_FAIL_ON": "validate"})
        self.assertEqual(original, (self.root / ".env").read_bytes())
        self.assertEqual([], list(self.root.glob(".env.setup.*")))

    def test_validation_failure_on_first_setup_does_not_create_env(self):
        self.run_script("setup.sh", self.setup_answers(), success=False,
                        extra_env={"DOCKER_FAIL_ON": "validate"})
        self.assertFalse((self.root / ".env").exists())
        self.assertEqual([], list(self.root.glob(".env.setup.*")))

    def test_failed_migration_does_not_start_application_services(self):
        self.run_script("setup.sh", self.setup_answers())
        result = self.run_script("start.sh", success=False, extra_env={"DOCKER_FAIL_ON": "migration"})
        calls = self.runtime_calls()
        self.assertEqual(3, len(calls))
        self.assertIn("migrate", calls[-1])
        self.assertIn("No volumes were removed", result.stderr)

    def test_start_rejects_an_exited_background_service(self):
        self.run_script("setup.sh", self.setup_answers())
        result = self.run_script("start.sh", success=False,
                                 extra_env={"DOCKER_FAIL_ON": "scheduler-exited"})
        self.assertIn("scheduler is exited", result.stderr)
        self.assertNotIn("Aeris is running at", result.stdout)

    def test_start_requires_setup_and_rejects_unknown_mode(self):
        self.run_script("start.sh", success=False)
        self.assertEqual([], self.runtime_calls())
        self.run_script("setup.sh", self.setup_answers())
        self.run_script("start.sh", arguments=("unknown",), success=False)
        self.assertEqual([], self.runtime_calls())

    def test_private_https_installer_rejects_unsafe_listener_input_before_docker(self):
        for arguments, message in (
            (("dns", "https://aeris.example.com", "10.42.0.1"), "lowercase DNS hostname"),
            (("proxy", "aeris.example.com", "0.0.0.0", "10.42.0.0/24", "ops@example.com"),
             "private IPv4 address"),
            (("proxy", "aeris.example.com", "10.42.0.1", "0.0.0.0/0", "ops@example.com"),
             "private IPv4 CIDR"),
            (("proxy", "aeris.example.com", "10.42.0.1", "10.42.0.0/24", "ops@example.com", "65536"),
             "HTTP port must be between"),
        ):
            with self.subTest(arguments=arguments):
                result = self.run_script("scripts/install-private-https.sh", arguments=arguments, success=False)
                self.assertIn(message, result.stderr)
        self.assertFalse((self.root / "docker.log").exists())


if __name__ == "__main__":
    unittest.main()
