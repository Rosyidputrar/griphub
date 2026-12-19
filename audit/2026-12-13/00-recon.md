# GripHub — Recon Context (shared)

- Repo: github.com/rosyidputrar/griphub (public fork of seseegy/griphub). Branch `main`. HEAD `9f6c700` (2026-11-08) "Release v1.0.137".
- Clone: /tmp/opencode/griphub-audit (READ-ONLY; never modify/push).
- Stack: Flutter/Dart app (219 .dart, ~52.6k LOC) + bundled Node.js agent host (TypeScript, ~19.8k LOC, esbuild via agent/build.mjs, runs locally through proot Debian/Alpine) + Android Kotlin glue (~2.8k LOC) + server bootstrap shell scripts.
- Build: Gradle Kotlin DSL (android/app/build.gradle.kts), flavors `full`/`play`, minSdk 26, ABIs arm64-v8a/armeabi-v7a/x86_64, Flutter version from pubspec.yaml 1.0.35+37 (CI bumps patch/build per run to v1.0.137). No proguard/minify config found.
- Entry points: lib/main.dart -> AgentController/AgentClient; agent/src/host.ts (JSONL over stdin/stdout; unix socket with --listen on server); android MainActivity/BridgeActivity/AgentService run the Node runtime; server/bootstrap.sh installs server mode.
- App layers: lib/agent/* = client/controller/transport/state; lib/ui/* = ~90 screens/widgets; android Kotlin: AgentRuntime/AgentService (process), SecureKey (Android Keystore), Panel/Companion/Widgets/Updater.
- Agent host modules: guard.ts (approvals/permissions), mcp.ts, web.ts, fs.ts, gitops.ts/gitsafe.ts, container.ts, keyring.ts (rotating API keys), secure.ts, memory.ts, sessions/runs, providers/router/pricing, smartrouter, subagent, verify, visiontranslate, dns (DoH), transport.
- Tests: 92 Dart tests (incl. golden), 66 Node test files (node:test); CI: .github/workflows/test.yml (analyze+test+node tests+shellcheck) and release.yml (pinned-SHA actions, main-only publish, secrets KEYSTORE_BASE64 etc.).
- Android: allowBackup=false; network_security_config allows cleartext only 127.0.0.1/localhost; permissions incl. MANAGE_EXTERNAL_STORAGE, SYSTEM_ALERT_WINDOW, REQUEST_INSTALL_PACKAGES, CAMERA, media projection; exported: MainActivity, ShareActivity, ProcessTextActivity, UpdateReceiver, NewChatTile.
- Docs: README.md, docs/privacy.html, server_agent.md, CHANGELOG.md. No TODO/FIXME in code. No .env/keystore tracked; .gitignore covers key.properties, *.jks/*.keystore.
- Constraints: no Flutter/Dart SDK installed (can't run analyze/tests); Node 22 + Python + JDK available. Network available.
