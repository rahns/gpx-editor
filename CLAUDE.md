# GPX to Reel

## Building
- Builds happen on the user's phone, in Foundry: `henge-project.json` is the project and the unsigned IPA is
  `GPXEditor.ipa` in the project folder, which the user installs themselves.
- Bump `version` in `henge-project.json` for each IPA the user will install (0.2.0 → 0.2.1 …), so they can tell
  builds apart, and keep `MARKETING_VERSION` in `project.yml` the same.
