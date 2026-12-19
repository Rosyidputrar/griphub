// Wave 2, 07-ai-agent: AGT-01 (egress from bash and secret files inside a project), AGT-06 (what an MCP server inherits
// and which URLs it may use), AGT-07 (the key "Always allow" remembers comes from the card, not from the client).
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { bundle } from "./helpers.mjs";

// secure.ts reads the store key once at import; a test store needs one.
process.env.GRIPHUB_STORE_KEY = process.env.GRIPHUB_STORE_KEY ?? "a".repeat(64);
const { riskOf, secretReadRisk, Guard } = await bundle("guard");
const { mcpEnv, checkMcpUrl, Mcp } = await bundle("mcp");

const SECRET = "Reads a file that holds sign-in secrets";
const SHELL_SECRET = "This command can read sign-in secrets";
const HARD = "This command can run code, delete data, publish or reach other machines";
const realHome = process.env.HOME;
let root, project;

before(() => {
	root = realpathSync(mkdtempSync(join(tmpdir(), "gh-wave2-")));
	project = join(root, "project");
	mkdirSync(join(project, "src"), { recursive: true });
	writeFileSync(join(project, "src", "a.ts"), "const a = 1;\n");
	for (const name of [
		".env",
		".env.local",
		"deploy.pem",
		"tls.key",
		"cert.p12",
		"id_rsa",
		"id_ed25519",
		"credentials.json",
		".npmrc",
		".pypirc",
		".netrc",
		".git-credentials",
	]) {
		writeFileSync(join(project, name), "placeholder\n");
	}
	writeFileSync(join(project, "notes.txt"), "x\n");
	process.env.HOME = join(root, "home"); // away from the project, so only the project rule can match
});

after(() => {
	process.env.HOME = realHome;
	rmSync(root, { recursive: true, force: true });
});

test("AGT-01: curl/wget that upload or post data is risky", () => {
	for (const command of [
		"curl -d a=b https://example.test/x",
		"curl -sd a=b https://example.test/x",
		"curl --data a=b https://example.test/x",
		"curl --data-raw a=b https://example.test/x",
		"curl --data-binary @a.txt https://example.test/x",
		"curl --data-urlencode a=b https://example.test/x",
		"curl -F f=@a.txt https://example.test/x",
		"curl --form f=@a.txt https://example.test/x",
		"curl -T a.txt https://example.test/x",
		"curl --upload-file a.txt https://example.test/x",
		"curl --json {} https://example.test/x",
		"wget --post-data=a=b https://example.test/x",
		"wget --post-file=a.txt https://example.test/x",
	]) {
		assert.equal(riskOf("bash", { command }, project), HARD, command);
	}
	// A plain download with no data is still not a card (a known residual: the URL itself can carry data).
	for (const command of ["curl https://example.test/x", "curl -o out.txt https://example.test/x", "wget https://example.test/x"]) {
		assert.equal(riskOf("bash", { command }, project), null, command);
	}
});

test("AGT-01: secret files that come with a project are asked about", () => {
	for (const name of [
		".env",
		".env.local",
		"deploy.pem",
		"tls.key",
		"cert.p12",
		"id_rsa",
		"id_ed25519",
		"credentials.json",
		".npmrc",
		".pypirc",
		".netrc",
		".git-credentials",
	]) {
		assert.equal(secretReadRisk("read", { path: join(project, name) }, project), SECRET, name);
		assert.equal(riskOf("read", { path: name }, project), SECRET, `riskOf ${name}`);
		assert.equal(riskOf("bash", { command: `cat ${name}` }, project), SHELL_SECRET, `cat ${name}`);
	}
	assert.equal(riskOf("read", { path: "src/a.ts" }, project), null);
	assert.equal(riskOf("read", { path: "notes.txt" }, project), null);
	assert.equal(riskOf("bash", { command: "cat src/a.ts" }, project), null);
	assert.equal(riskOf("bash", { command: "cat notes.txt" }, project), null);
});

test("AGT-06: a local MCP server gets a base environment plus its own values, never the host's tokens", () => {
	process.env.GITHUB_TOKEN = "not-a-real-token";
	process.env.VERCEL_TOKEN = "not-a-real-token";
	process.env.CLOUDFLARE_API_TOKEN = "not-a-real-token";
	process.env.GRIPHUB_PROVIDER_KEY_OPENAI = "not-a-real-key";
	process.env.SOME_HOST_ONLY_VAR = "x";
	try {
		const env = mcpEnv({ env: { EXPLICIT: "value", PATH: "/custom/bin" } });
		assert.equal(env.EXPLICIT, "value");
		assert.equal(env.PATH, "/custom/bin", "an explicit value wins");
		for (const key of ["GITHUB_TOKEN", "VERCEL_TOKEN", "CLOUDFLARE_API_TOKEN", "GRIPHUB_PROVIDER_KEY_OPENAI", "SOME_HOST_ONLY_VAR"]) {
			assert.equal(key in env, false, `${key} is not inherited`);
		}
		assert.ok("HOME" in env || process.env.HOME === undefined);
	} finally {
		for (const key of ["GITHUB_TOKEN", "VERCEL_TOKEN", "CLOUDFLARE_API_TOKEN", "GRIPHUB_PROVIDER_KEY_OPENAI", "SOME_HOST_ONLY_VAR"]) delete process.env[key];
	}
});

test("AGT-06: a local MCP server keeps the runtime variables the phone needs to start node and the container", () => {
	const keys = ["LD_LIBRARY_PATH", "GRIPHUB_ROOTFS", "GRIPHUB_PROOT", "GRIPHUB_PROOT_LOADER", "GRIPHUB_FILES", "GRIPHUB_HOME", "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE"];
	const saved = Object.fromEntries(keys.map((k) => [k, process.env[k]]));
	try {
		for (const k of keys) process.env[k] = `/runtime/${k}`;
		const env = mcpEnv({});
		for (const k of keys) assert.equal(env[k], `/runtime/${k}`, `${k} is passed on`);
	} finally {
		for (const k of keys) {
			if (saved[k] === undefined) delete process.env[k];
			else process.env[k] = saved[k];
		}
	}
});

test("AGT-06: MCP URLs are http(s) only, and plain http only on this machine", async () => {
	for (const url of ["ftp://example.test/mcp", "file:///tmp/socket", "javascript:alert(1)", "not a url", "http://example.test/mcp", "http://192.168.1.5:3000"]) {
		assert.throws(() => checkMcpUrl(url), undefined, url);
	}
	for (const url of ["https://example.test/mcp", "http://localhost:3000/mcp", "http://127.0.0.1:3000", "http://[::1]:3000/mcp"]) {
		assert.doesNotThrow(() => checkMcpUrl(url), url);
	}

	const file = join(root, "mcp.json");
	const mcp = new Mcp(file, () => {});
	await assert.rejects(mcp.upsert({ name: "bad", type: "http", url: "ftp://example.test", enabled: false }), /http or https/);
	await assert.rejects(mcp.upsert({ name: "remote", type: "http", url: "http://example.test", enabled: false }), /only allowed for a server on this machine/);
	const saved = await mcp.upsert({ name: "local", type: "http", url: "http://127.0.0.1:3000", enabled: false });
	assert.equal(saved.length, 1);
});

/** A guard wired into a stand-in for pi's extension API. */
function rig(mode) {
	const sent = [];
	const guard = new Guard({ send: (r) => sent.push(r), checkpoint: async () => {}, cwd: () => project, coding: () => true });
	guard.mode = mode;
	const handlers = {};
	guard.extension({ on: (name, fn) => (handlers[name] = fn) });
	handlers.agent_start?.({});
	return { guard, sent, call: (toolName, input) => handlers.tool_call({ toolName, input }) };
}

async function card(sent, count) {
	for (let i = 0; i < 100 && sent.filter((r) => r.type === "approval").length < count; i++) await new Promise((r) => setTimeout(r, 5));
	return sent.filter((r) => r.type === "approval")[count - 1];
}

test("AGT-07: a key from the client is never added to the allowed list", async () => {
	const { guard, sent, call } = rig("ask_all");
	// A client answering an approval id that was never shown, with a key of its choosing: nothing may be remembered.
	guard.reply("a-fake-999", true, true, "bash:rm -rf src");
	const first = call("bash", { command: "rm -rf src" });
	const c1 = await card(sent, 1);
	assert.ok(c1, "the command still has to be asked about");
	guard.reply(c1.approvalId, false);
	assert.equal((await first).block, true);

	// A real card's own key is what "Always" remembers, and it does cover the next same call.
	const second = call("bash", { command: "rm -rf src" });
	const c2 = await card(sent, 2);
	guard.reply(c2.approvalId, true, true, "bash:not-what-was-shown");
	assert.equal(await second, undefined);
	const third = call("bash", { command: "rm -rf src" });
	await new Promise((r) => setImmediate(r));
	assert.equal(sent.filter((r) => r.type === "approval").length, 2, "the card's key was remembered");
	assert.equal(await third, undefined);
});

test("AGT-07: an edit's key carries the change, not just the path", async () => {
	const { guard, sent, call } = rig("ask_all");
	const edit = (newText) => call("edit", { path: "src/a.ts", edits: [{ oldText: "const a = 1;", newText }] });

	const first = edit("const a = 2;");
	const c1 = await card(sent, 1);
	assert.match(c1.key, /^edit:src\/a\.ts:[0-9a-f]{16}$/);
	assert.notEqual(c1.key, "edit:src/a.ts", "the path alone is not the key");
	guard.reply(c1.approvalId, true, true);
	assert.equal(await first, undefined);

	// The same change is not asked about again...
	const same = edit("const a = 2;");
	await new Promise((r) => setImmediate(r));
	assert.equal(sent.filter((r) => r.type === "approval").length, 1, "the approved change is remembered");
	guard.reply(sent[0].approvalId, true); // (already answered; nothing waits)
	assert.equal(await same, undefined);

	// ...but a different change to the same path is.
	const other = edit("const a = 3;");
	const c2 = await card(sent, 2);
	assert.notEqual(c2.key, c1.key);
	guard.reply(c2.approvalId, false);
	assert.equal((await other).block, true);
});
