# Publishing guide (maintainers)

One-time setup on your workstation (do not publish from a production VPS
checkout that contains `reports/`/`backups/` — they are git-ignored, but
verify with `git status` before every commit):

```bash
cd vps-vpn-cleaner
# 1) Verify nothing host-specific or secret is tracked:
grep -RInE '([0-9]{1,3}\.){3}[0-9]{1,3}|privkey|BEGIN .*PRIVATE KEY' \
  --exclude-dir=reports --exclude-dir=backups --exclude-dir=.git . || true
git status --short
bash tests/run-all-tests.sh

# 2) Create the release checksum (after the final script edit):
sha256sum vpn-cleaner.sh > vpn-cleaner.sh.sha256

# 3) Initialise and push:
git init -b main
git add .
git commit -m "vps-vpn-cleaner V1.0.0"
git tag v1.0.0
git remote add origin https://github.com/OWNER/REPOSITORY.git
git push -u origin main
git push origin v1.0.0
```

Replace `OWNER/REPOSITORY` in README.md's one-command example with the real
coordinates **in the same commit or immediately after**, and re-issue the
checksum if the script itself changes.

Verify a published raw download end-to-end (on a throwaway VM):

```bash
curl -fsSLo /tmp/vpn-cleaner.sh https://raw.githubusercontent.com/OWNER/REPOSITORY/main/vpn-cleaner.sh
curl -fsSLo /tmp/vpn-cleaner.sh.sha256 https://raw.githubusercontent.com/OWNER/REPOSITORY/main/vpn-cleaner.sh.sha256
cd /tmp && sha256sum -c vpn-cleaner.sh.sha256 && bash vpn-cleaner.sh --dry-run
```

Release checklist:
- [ ] `bash -n vpn-cleaner.sh` and `tests/run-all-tests.sh` pass
- [ ] ShellCheck clean if available
- [ ] CHANGELOG.md entry for the new version; `VERSION` in the script bumped
- [ ] `vpn-cleaner.sh.sha256` regenerated **after** the last script change
- [ ] `git status` shows no reports/backups/secrets staged
- [ ] Tag pushed (`vX.Y.Z`); GitHub Release notes link the checksum
- [ ] Dry-run verified on a clean Ubuntu 24.04 VM and on a VPN-panel VM
