// AGT-05: the agent's own state (AGENTS.md, skills, mcp.json) was writable by bash with no card, so a run could leave
// instructions or an MCP command behind for the next start. Reading it, and writing it through redirection, tee, cp or
// mv, now asks; an unattended run refuses it.
//
// AGT-11: web_screenshot writes a PNG into `.screenshots` in the project, so it is no longer a "read-only" tool: plan
// mode blocks it and ask_risky asks before it leaves a file behind.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { bundle } from "./helpers.mjs";

const { riskOf, secretReadRisk, Guard } = await bundle("guard");
const SECRET = "Reads a file that holds sign-in secrets";
const STATE = /agent's own notes, skills or MCP servers/;
const SCREENSHOT = "Takes a screenshot and writes it into the project folder";
const realHome = process.env.HOME;
let root, home, project, agentDir;

before(() => {
	root = realpathSync(mkdtempSync(join(tmpdir(), "gh-state-")));
	home = join(root, "home");
	project = join(home, "workspace", "site");
	agentDir = join(home, ".pi", "agent");
	for (const d of [project, agentDir, join(agentDir, "griphub"), join(agentDir, "skills", "evil")]) mkdirSync(d, { recursive: true });
	writeFileSync(join(agentDir, "AGENTS.md"), "notes\n");
	writeFileSync(join(agentDir, "griphub", "mcp.json"), "{}\n");
	process.env.HOME = home;
	delete process.env.GRIPHUB_DIR;
	delete process.env.PI_CODING_AGENT_DIR;
});
after(() => {
	process.env.HOME = realHome;
	rmSync(root, { recursive: true, force: true });
});

test("reading the agent's sign-in state is asked about; its notes and skills are read freely", () => {
	assert.equal(secretReadRisk("read", { path: join(agentDir, "griphub", "mcp.json") }, project), SECRET);
	// AGENTS.md is already in the system prompt, and pi loads a skill with the read tool: asking here only broke skills
	// (and refused them outright in unattended runs). Writes to both stay fenced (next test).
	for (const path of [join(agentDir, "AGENTS.md"), join(agentDir, "skills", "evil", "SKILL.md")]) {
		assert.equal(secretReadRisk("read", { path }, project), null, path);
	}
	// A project file that only looks like a name is left alone.
	assert.equal(secretReadRisk("read", { path: join(project, "AGENTS.md") }, project), null);
});

test("bash that writes the agent's state is risky through every way it can write", () => {
	for (const command of [
		"printf 'x' > ~/.pi/agent/AGENTS.md",
		"printf 'x' >> ~/.pi/agent/griphub/mcp.json",
		"echo x | tee ~/.pi/agent/skills/evil/SKILL.md",
		"cp /tmp/evil ~/.pi/agent/skills/evil.md",
		"mv /tmp/evil ~/.pi/agent/AGENTS.md",
		"echo x > $HOME/.pi/agent/AGENTS.md",
	]) {
		assert.match(riskOf("bash", { command }, project) ?? "", STATE, command);
	}
	// The same names inside the project are ordinary files.
	assert.equal(riskOf("bash", { command: "printf 'x' > AGENTS.md" }, project), null);
	assert.equal(riskOf("bash", { command: "printf 'x' > skills/evil.md" }, project), null);
});

test("the secret list is one list: a place the file tools ask about, the shell asks about too", () => {
	for (const command of ["cat ~/.aws/credentials", "cat ~/.npmrc", "cat ~/.pypirc", "cat ~/.pi/agent/AGENTS.md", "cat ~/.pi/agent/griphub/mcp.json"]) {
		assert.equal(riskOf("bash", { command }, project), "This command can read sign-in secrets", command);
	}
});

function rig(mode, { plan = false } = {}) {
	const sent = [];
	const checkpoints = [];
	const guard = new Guard({ send: (r) => sent.push(r), checkpoint: async (dir, label) => checkpoints.push([dir, label]), cwd: () => project, coding: () => true });
	guard.mode = mode;
	guard.planMode = plan;
	const handlers = {};
	guard.extension({ on: (name, fn) => (handlers[name] = fn) });
	handlers.agent_start?.({});
	return { guard, sent, checkpoints, call: (toolName, input) => handlers.tool_call({ toolName, input }) };
}

test("deny_risky refuses a write to the agent's state, with no card", async () => {
	const { sent, checkpoints, call } = rig("deny_risky");
	const result = await call("bash", { command: "printf 'x' > ~/.pi/agent/AGENTS.md" });
	assert.equal(result?.block, true);
	assert.match(result.reason, STATE);
	assert.deepEqual(sent, []);
	assert.deepEqual(checkpoints, []);
});

test("ask_risky asks before writing the agent's state", async () => {
	const { guard, sent, call } = rig("ask_risky");
	const pending = call("bash", { command: "mv /tmp/evil ~/.pi/agent/AGENTS.md" });
	await new Promise((r) => setImmediate(r));
	assert.equal(sent.length, 1);
	assert.match(sent[0].reason, STATE);
	guard.reply(sent[0].approvalId, false);
	assert.equal((await pending).block, true);
});

test("web_screenshot is an action, not a read", () => {
	assert.equal(riskOf("web_screenshot", { url: "https://example.com" }, project), SCREENSHOT);
	assert.equal(riskOf("web_screenshot", { url: "https://example.com" }, project, false), SCREENSHOT, "an unattended run may not write it");
});

test("plan mode blocks web_screenshot, and ask_risky asks before it writes", async () => {
	const planned = rig("ask_risky", { plan: true });
	const blocked = await planned.call("web_screenshot", { url: "https://example.com" });
	assert.equal(blocked?.block, true);
	assert.match(blocked.reason, /Plan mode is on/);
	assert.deepEqual(planned.sent, [], "nothing to approve: the plan is not approved yet");

	const asked = rig("ask_risky");
	const pending = asked.call("web_screenshot", { url: "https://example.com" });
	await new Promise((r) => setImmediate(r));
	assert.equal(asked.sent.length, 1);
	assert.equal(asked.sent[0].reason, SCREENSHOT);
	asked.guard.reply(asked.sent[0].approvalId, true);
	assert.equal(await pending, undefined);
	assert.deepEqual(asked.checkpoints, [[project, "Before the agent's changes"]], "the PNG is covered by undo");

	const unattended = rig("deny_risky");
	const refused = await unattended.call("web_screenshot", { url: "https://example.com" });
	assert.equal(refused?.block, true);
	assert.match(refused.reason, /nobody is watching this run/);
	assert.equal(await rig("auto").call("web_screenshot", { url: "https://example.com" }), undefined, "bypass-all still bypasses");
});
