// Browsing other chats while one works (Fitur 8), in the real host on the mock router: another chat is read from its
// file while chat A's turn runs, A is not disturbed and ends whole, A stays the one chat at work (opening another is
// still refused mid-turn), and nothing outside this host's chat files can be read this way.
import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { host } from "./router-host.mjs";

test("chat B is read while chat A works; A goes on to the end and stays the one at work", async (t) => {
	const h = await host(t, { MOCK_TEXT: "Bagian satu." });
	// Chat B, finished earlier.
	const b = await h.call("new_session", { chatMode: "chat" });
	await h.turn("Ini chat B");
	const bFile = (await h.call("state")).sessionFile;
	assert.ok(bFile && b);
	// Chat A: its reply is held open (the mock streams, then waits for the release file).
	const release = join(h.dir, "release");
	rmSync(release);
	await h.call("new_session", { chatMode: "chat" });
	const aState = await h.call("state");
	const done = h.records.length;
	await h.call("prompt", { text: "Tugas panjang di A" });
	await new Promise((r) => setTimeout(r, 300));
	assert.equal((await h.call("state")).isStreaming, true, "A is working");

	// B is read without opening it.
	const read = await h.call("session_read", { path: bFile });
	assert.equal(read.chatMode, "chat");
	assert.deepEqual(read.messages.map((m) => m.role), ["user", "assistant"]);
	assert.match(JSON.stringify(read.messages[0].content), /Ini chat B/);
	assert.ok(read.messages[1].griphubCost, "the reply carries its cost, as in the open chat");
	// The open chat is still A, still working.
	const during = await h.call("state");
	assert.equal(during.sessionId, aState.sessionId);
	assert.equal(during.isStreaming, true);
	// Opening B for real is still refused while A works: never two chats at work.
	const open = await h.raw("open_session", { path: bFile });
	assert.equal(open.ok, false);
	assert.match(open.error, /still working/);

	// A ends, whole.
	writeFileSync(release, "");
	await h.until((r) => r.type === "agent_done" && h.records.indexOf(r) >= done && !r.retrying, 30_000, "A's end");
	const messages = await h.call("messages");
	const reply = messages.findLast((m) => m.role === "assistant");
	assert.match(JSON.stringify(reply.content), /Bagian satu\. Selesai\./, "the whole reply, not cut off");
	// Now B can be opened.
	assert.equal((await h.call("open_session", { path: bFile })).sessionId, read.sessionId);
});

test("only this host's chat files can be read", async (t) => {
	const h = await host(t);
	for (const path of ["/etc/passwd", join(h.agentDir, "settings.json"), join(h.agentDir, "sessions", "..", "auth.json")]) {
		const r = await h.raw("session_read", { path });
		assert.equal(r.ok, false, path);
		assert.match(r.error, /Not a chat of this agent/);
	}
	const gone = await h.raw("session_read", { path: join(h.agentDir, "sessions", "x", "gone.jsonl") });
	assert.equal(gone.ok, false);
	assert.match(gone.error, /no longer exists/);
	assert.equal(existsSync(join(h.agentDir, "sessions", "x", "gone.jsonl")), false, "reading creates nothing");
});

// FUNC-A-05: chat search reads the words inside a chat, not only its title.
test("chat search finds a word said later in the conversation", async (t) => {
	const h = await host(t);
	await h.call("new_session", { chatMode: "chat" });
	await h.turn("Judul biasa saja");
	await h.turn("Ada kata alfabetrahasia di pesan kedua");
	const found = await h.call("session_search", { query: "alfabetrahasia" });
	assert.equal(found.length, 1);
	assert.match(found[0].snippet, /alfabetrahasia/, "the line that matched comes with the chat");
	assert.match(found[0].path, /\.jsonl$/);
	// The first message only: still found, and nothing when the word is nowhere.
	assert.equal((await h.call("session_search", { query: "Judul biasa" })).length, 1);
	assert.deepEqual(await h.call("session_search", { query: "tidakadadalamchat" }), []);
	assert.deepEqual(await h.call("session_search", { query: "  " }), [], "an empty query finds nothing");
});

// FUNC-A-07: sent attachment copies are kept out of git by the repository's own exclude file.
test("attachment copies never show as project changes", async (t) => {
	const { execFileSync } = await import("node:child_process");
	const { mkdirSync, readFileSync, writeFileSync } = await import("node:fs");
	const h = await host(t);
	execFileSync("git", ["init", "-q"], { cwd: h.ws });
	const prep = await h.call("attachments_prepare");
	assert.equal(prep.dir, join(h.ws, ".attachments"));
	const exclude = readFileSync(join(h.ws, ".git", "info", "exclude"), "utf8");
	assert.match(exclude, /^\.attachments\/$/m, "git's own exclude says so, not a project file");
	// Called again it does not add the line twice.
	await h.call("attachments_prepare");
	assert.equal(readFileSync(join(h.ws, ".git", "info", "exclude"), "utf8").match(/^\.attachments\/$/gm).length, 1);
	mkdirSync(join(h.ws, ".attachments"), { recursive: true });
	writeFileSync(join(h.ws, ".attachments", "1_0_photo.png"), "x");
	const status = await h.call("git_status");
	assert.equal(status.repo, true);
	assert.deepEqual(status.files.map((f) => f.path), [], "the copies are not changes");
});

// FUNC-A-03: after a summary, a visible message names its own entry, not the oldest turn's.
test("a message kept past a summary keeps its own fork entry", async (t) => {
	// A small window so the host summarizes on its own after a few turns.
	const h = await host(t, { MOCK_TEXT: "Oke." }, {});
	await h.call("settings_set", { settings: { compactAt: 25_000 } });
	// Each prompt is about 10k tokens.
	const say = async (i) => {
		const done = h.records.length;
		await h.call("prompt", { text: `Langkah ${i}: ${"kata ".repeat(8000)}` });
		await h.until((r) => r.type === "agent_done" && h.records.indexOf(r) >= done && !r.retrying, 30_000, "for the turn");
	};
	for (let i = 0; i < 4; i++) await say(i);
	const end = await h.until((r) => r.type === "event" && r.event.type === "compaction_end", 30_000, "for the summary");
	assert.equal(end.event.errorMessage, undefined);
	const history = await h.call("messages");
	const visible = history.filter((m) => m.role === "user");
	assert.ok(visible.length > 0 && visible.length < 4, "the older turns are summarized away");
	const points = await h.call("fork_points");
	for (const m of visible) {
		assert.ok(m.griphubEntryId, "each kept message says which entry it is");
		const point = points.find((p) => p.entryId === m.griphubEntryId);
		assert.ok(point, "the visible message is one of the fork points");
		assert.equal(point.text.split(":")[0], m.content[0].text.split(":")[0], "the same turn, not the oldest one");
	}
	// The ids the app fills in for a live message are the visible ones, in order.
	const ids = await h.call("user_entry_ids");
	assert.deepEqual(ids, visible.map((m) => m.griphubEntryId));
	// Rewinding by that id gives that turn's words back, not the first message in the file.
	const last = visible.at(-1);
	const turnNo = last.content[0].text.split(":")[0].split(" ")[1];
	const edit = await h.call("edit_message", { entryId: last.griphubEntryId });
	assert.ok(edit.text.startsWith(`Langkah ${turnNo}:`), edit.text.slice(0, 40));
});
