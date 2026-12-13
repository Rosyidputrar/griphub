// NET-04: plain http is only allowed to this machine. MCP already had this rule; ntfy, the custom DoH endpoint and
// skill downloads now share it.
import { test } from "node:test";
import assert from "node:assert/strict";
import { bundle, tempDir } from "./helpers.mjs";

const { Skills } = await bundle("skills");
const { validateCustomDohUrl } = await bundle("dns");

test("a skill cannot be fetched over public http", async (t) => {
	const dir = tempDir(t);
	const skills = new Skills(dir, dir, () => undefined);
	await assert.rejects(skills.install("http://example.com/SKILL.md", () => {}), /https/);
	await assert.rejects(skills.install("http://93.184.216.34/SKILL.md", () => {}), /https/);
});

test("a custom DoH endpoint must be https, or http on this phone", () => {
	assert.match(validateCustomDohUrl("http://dns.example/dns-query"), /https/);
	assert.match(validateCustomDohUrl("http://10.0.0.5/dns-query"), /https/);
	assert.equal(validateCustomDohUrl("http://127.0.0.1:8053/dns-query"), null);
	assert.equal(validateCustomDohUrl("https://dns.example/dns-query"), null);
	assert.equal(validateCustomDohUrl(""), null);
});
