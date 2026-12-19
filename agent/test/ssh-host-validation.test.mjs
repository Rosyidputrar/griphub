// NET-06: an SSH host's host/user become lines in ~/.ssh/config, so values that could add directives of
// their own (a newline, a space) are rejected instead of saved.
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const here = dirname(fileURLToPath(import.meta.url));
// Inside agent/ so the bundle resolves agent/node_modules; build/ is ignored by git.
mkdirSync(join(here, "..", "build"), { recursive: true });
const out = mkdtempSync(join(here, "..", "build", "ssh-host-test-"));

const hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIABn0o4m7AzJb8wgXq1z+8+KtuqK5nyX6AX9nOQI2zVG";

/** Bundles one source module (its own imports included) and imports it. */
async function bundle(name) {
	const outfile = join(out, `${name}.mjs`);
	await build({
		entryPoints: [join(here, "..", "src", `${name}.ts`)],
		outfile,
		bundle: true,
		platform: "node",
		format: "esm",
		packages: "external",
		logLevel: "error",
	});
	return import(pathToFileURL(outfile).href);
}

test("NET-06: SSH hosts reject line breaks, spaces and out-of-range ports", async () => {
	// secure.ts no longer reads the key at import (SEC-01): initialize it for every bundle.
	const secure = await bundle("secure");
	secure.initStoreKey("0".repeat(64));
	const { Integrations } = await bundle("integrations");
	// saveSshHost writes ~/.ssh/config: keep it out of the real home.
	const home = mkdtempSync(join(out, "home-"));
	const previous = process.env.HOME;
	process.env.HOME = home;
	try {
		const it = new Integrations(mkdtempSync(join(out, "agent-")), mkdtempSync(join(out, "ws-")), {
			// NET-05: saving a host now reads its key first; these tests are about the values, not the network.
			sshKeyscan: async () => hostKey,
		});

		for (const host of [
			"example.test\nProxyCommand evil",
			"example.test\rProxyCommand evil",
			"exa mple.test",
			"example.test\tProxyCommand evil",
			"-oProxyCommand=evil",
		]) {
			await assert.rejects(it.saveSshHost({ host, user: "me" }), /host must be a hostname or IP/, host);
		}
		for (const user of ["Me", "me name", "me\nProxyCommand evil", "-me", "m".repeat(33), ""]) {
			await assert.rejects(it.saveSshHost({ host: "example.test", user }), /user/, user);
		}
		for (const port of [0, -1, 65536, 1.5, Number.NaN]) {
			await assert.rejects(it.saveSshHost({ host: "example.test", user: "me", port }), /port must be a whole number/, `${port}`);
		}

		// Valid values are trimmed and the defaults kept.
		await it.saveSshHost({ host: "  example.test  ", user: "  me  " });
		assert.deepEqual(
			it.summary().ssh.hosts.map((h) => [h.host, h.user, h.port]),
			[["example.test", "me", 22]],
		);
		await it.saveSshHost({ host: "2001:db8::1", user: "root", port: 2222 });
		await it.saveSshHost({ host: "box_lan.local", user: "deploy_bot", port: "2200" });
		assert.deepEqual(
			it.summary().ssh.hosts.map((h) => [h.host, h.user, h.port]),
			[
				["example.test", "me", 22],
				["2001:db8::1", "root", 2222],
				["box_lan.local", "deploy_bot", 2200],
			],
		);
	} finally {
		process.env.HOME = previous;
	}
});
