// readZip (src/workbench.ts) reads a user-chosen restore file: its central directory is untrusted input. These cases
// pin the bounds checks and the per-entry/total caps (SEC-08).
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { test } from "node:test";
import { bundle } from "./helpers.mjs";

const { readZip, writeZip } = await bundle("workbench");

const SIG_CENTRAL = Buffer.from([0x50, 0x4b, 0x01, 0x02]);
const SIG_EOCD = Buffer.from([0x50, 0x4b, 0x05, 0x06]);

function centralOf(zip) {
	const p = zip.lastIndexOf(SIG_CENTRAL);
	assert.ok(p >= 0, "the test zip has a central directory");
	return p;
}

test("readZip round-trips what writeZip wrote, folders left out", () => {
	const zip = writeZip([
		{ name: "agent/sessions/a.jsonl", data: Buffer.from('{"type":"session"}\n') },
		{ name: "workspace/notes.txt", data: Buffer.from("hello") },
		{ name: "agent/empty.txt", data: Buffer.alloc(0) },
	]);
	const out = readZip(zip);
	assert.deepEqual(
		out.map((e) => [e.name, e.data.toString()]),
		[
			["agent/sessions/a.jsonl", '{"type":"session"}\n'],
			["workspace/notes.txt", "hello"],
			["agent/empty.txt", ""],
		],
	);
});

test("readZip refuses a name length that runs past the buffer", () => {
	const zip = writeZip([{ name: "a.txt", data: Buffer.from("hi") }]);
	zip.writeUInt16LE(0xffff, centralOf(zip) + 28);
	assert.throws(() => readZip(zip), /out of bounds|past the buffer/);
});

test("readZip refuses a local header offset outside the buffer", () => {
	const zip = writeZip([{ name: "a.txt", data: Buffer.from("hi") }]);
	zip.writeUInt32LE(zip.length + 10, centralOf(zip) + 42);
	assert.throws(() => readZip(zip), /out of bounds/);
});

test("readZip refuses more entries than the cap", () => {
	const zip = writeZip([{ name: "a.txt", data: Buffer.from("hi") }]);
	const eocd = zip.lastIndexOf(SIG_EOCD);
	zip.writeUInt16LE(500, eocd + 10);
	assert.throws(() => readZip(zip, { entries: 100 }), /too many entries/);
});

test("readZip refuses a stored entry over the per-entry cap", () => {
	const zip = writeZip([{ name: "random.bin", data: randomBytes(4096) }]);
	assert.throws(() => readZip(zip, { entry: 1024 }), /too large/);
});

test("readZip stops an inflate bomb at maxOutputLength", () => {
	// Zeros compress to almost nothing but inflate to 64 KiB: the cap must stop the output, not just the input.
	const zip = writeZip([{ name: "bomb.bin", data: Buffer.alloc(64 * 1024) }]);
	assert.throws(() => readZip(zip, { entry: 1024 }), /too large or damaged/);
});

test("readZip refuses a total over the cap", () => {
	const zip = writeZip([
		{ name: "a.bin", data: randomBytes(2048) },
		{ name: "b.bin", data: randomBytes(2048) },
	]);
	assert.throws(() => readZip(zip, { total: 3000 }), /Zip is too large/);
});
