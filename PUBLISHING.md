# Publishing guide (maintainers)

Repository: **https://github.com/GM-WEB-140200/vps-vpn-cleaner** (public).
Releases are published as annotated tags (`v1.0.0`, `v1.0.1`, …) — never move
or overwrite an existing tag. Raw URLs in README pin the release tag, not the
mutable `main` branch.

For a new release from a clean checkout:

```bash
cd vps-vpn-cleaner
# 1) Verify nothing host-specific or secret is tracked:
grep -RInE '([0-9]{1,3}\.){3}[0-9]{1,3}|privkey|BEGIN .*PRIVATE KEY' \
  --exclude-dir=reports --exclude-dir=backups --exclude-dir=.git . || true
git status --short
bash -n vpn-cleaner.sh
bash tests/run-all-tests.sh

# 2) Bump VERSION in vpn-cleaner.sh + CHANGELOG.md entry, then regenerate
#    the checksum AFTER the final script edit:
sha256sum vpn-cleaner.sh > vpn-cleaner.sh.sha256
sha256sum -c vpn-cleaner.sh.sha256

# 3) Commit on main, tag, push (no force-push):
git add .
git status --short   # confirm: only intended files, no reports/backups/secrets
git commit -m "Release vX.Y.Z"
git tag -a vX.Y.Z -m "vX.Y.Z"
git push origin main
git push origin vX.Y.Z
```

Verify the published release (on any machine):

```bash
curl -fsSLo /tmp/vpn-cleaner.sh https://raw.githubusercontent.com/GM-WEB-140200/vps-vpn-cleaner/vX.Y.Z/vpn-cleaner.sh
curl -fsSLo /tmp/vpn-cleaner.sh.sha256 https://raw.githubusercontent.com/GM-WEB-140200/vps-vpn-cleaner/vX.Y.Z/vpn-cleaner.sh.sha256
cd /tmp && sha256sum -c vpn-cleaner.sh.sha256
bash vpn-cleaner.sh --dry-run
```

Release checklist:
- [ ] `bash -n vpn-cleaner.sh` and `tests/run-all-tests.sh` pass (ShellCheck too, if available)
- [ ] CHANGELOG.md entry for the new version; `VERSION` in the script bumped
- [ ] `vpn-cleaner.sh.sha256` regenerated **after** the last script change
- [ ] `git status` shows no reports/backups/secrets staged
- [ ] New tag pushed; README quick-start URLs point at that tag
- [ ] Dry-run verified on a clean Ubuntu 24.04 VM and on a VPN-panel VM
