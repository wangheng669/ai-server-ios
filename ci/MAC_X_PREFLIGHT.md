# Linux preflight

The `Linux preflight` job in `ai-merge-to-main.yml` runs on a GitHub-hosted Ubuntu
runner for `codex/**` pushes. It checks the task diff against `origin/main`,
validates changed shell scripts and workflow YAML, and inspects the project's
no-test policy.

The serialized central Mac job starts after preflight succeeds. It receives the
preflight duration and start time for deployment reporting. Xcode build, merge,
and device delivery run on the central Mac.

For a local check with Ruby installed, fetch `origin/main` and run the script from
the repository root:

```sh
git fetch --no-tags origin main:refs/remotes/origin/main
IOS_PREFLIGHT_SKIP_FETCH=true ./ci/linux-preflight.sh origin/main
```

The central Mac's local fallback runs the same script when GitHub Actions is
unavailable. The GitHub workflow uses a hosted runner, so the old `mac-x-preflight`
runner registration is no longer required for it.
