## Summary

Briefly describe what changed and why.

## Verification

- [ ] `swift test --skip Scale200kBenchmarkTests` passed locally with zero failures
- [ ] `./scripts/package-app.sh release` built and passed `codesign --verify --deep --strict dist/SonoKeep.app` (if app code changed)
- [ ] `node website/verify.mjs` passed (if `website/` changed)
- [ ] Updated `docs/APP_INTERACTION_GRAPH.md` and `ShortcutCatalog` if UI controls or shortcuts changed
- [ ] Confirmed read-only default file safety (`TagWritePolicy`) and CUE library-only guard remain intact
