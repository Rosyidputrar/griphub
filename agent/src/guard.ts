/**
 * The app's inline pi extension: approvals before risky tool calls, plan
 * mode (read-only until the plan is approved), dev-server detection from
 * command output, and a checkpoint before the agent starts changing files.
 */

import { createHash } from "node:crypto";
import { lstatSync, readlinkSync, realpathSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { generateUnifiedPatch, type ExtensionAPI } from "@earendil-works/pi-coding-agent";

/**
 * When the agent must ask before acting. `deny_risky` is for runs nobody is watching (a server's background tasks):
 * what `ask_risky` would ask about is refused outright instead, since there is nobody to answer.
 */
export type ApprovalMode = "ask_all" | "ask_risky" | "auto" | "deny_risky";

/** An approval card as the host sends it. */
export interface ApprovalRecord {
	type: "approval";
	approvalId: string;
	toolName: string;
	summary: string;
	reason: string;
	key: string;
	/** For `edit` and `write`: what the file would become, as a unified patch. Absent when it can't be worked out. */
	patch?: string;
}

export interface GuardHooks {
	send(record: object): void;
	/** Snapshot the working tree before the agent's first file change in a run. */
	checkpoint(cwd: string, label: string): Promise<void>;
	cwd(): string;
	/** Which chat the call belongs to (its session file), for what is asked once per chat. */
	chat?(): string;
	/**
	 * Whether the open chat is a coding chat. A chat-mode chat (chatmode.ts) has nothing to plan and no project to
	 * snapshot: plan mode (one switch for the app) and the checkpoint before the first change are left out there.
	 * Absent: always a coding chat.
	 */
	coding?(): boolean;
}

/** Whether [path] is [dir] or somewhere inside it (lexically; resolve links first where they matter). */
export function isInside(path: string, dir: string): boolean {
	const rel = relative(resolve(dir), resolve(dir, path));
	return rel === "" || (rel !== ".." && !rel.startsWith("../") && !isAbsolute(rel));
}

/** Tools that change nothing; never need approval and stay on in plan mode. */
// remember only proposes a memory; the user decides on its own card (memory.ts), so it is not asked about twice.
// web_screenshot is not here: it writes a PNG into `.screenshots` in the project (AGT-11), so plan mode and
// ask_risky must treat it as an action, not as a read.
const READ_ONLY = new Set(["read", "grep", "find", "ls", "web_search", "web_fetch", "todo_write", "remember"]);

/**
 * Commands worth a second look before they run. The flag patterns allow any
 * flags before the dangerous one: `rm -v -rf` and `git -C x push --force`
 * used to slip through because only the first flag was examined.
 *
 * This is a list of shapes, not a shell parser. A path built at run time
 * (`"~/.gr"+"iphub"`) or a glob only a shell expands (`~/.gr*phub`) is still
 * not understood, and a program can open a file itself without naming it in
 * the command. The OS box/container is the real fence; this is the speed bump
 * in front of it. Order matters: the hard shapes below are checked before the
 * read-only allowlist, so `find . -delete` is not mistaken for `find .`.
 */
const RISKY_BASH = [
	/\brm\b[^;&|]*(-[a-z]*r|-[a-z]*f|--recursive|--force)/i,
	/\bgit\b[^;&|]*\b(push|reset\s+--hard|clean\s+-[a-z]*f|checkout\s+--\s|branch\s+-D|rebase)\b/i,
	/\bfind\b[^;&|]*\s-(?:delete|exec|execdir|ok|okdir|fprint|fprint0|fprintf|fls)\b/i,
	/\b(vercel|netlify|wrangler|firebase)\b.*\b(deploy|--prod)\b/i,
	/\bnpm\s+publish\b|\bpip\s+upload\b|\btwine\s+upload\b/i,
	/\b(curl|wget)\b[^|]*\|\s*(sudo\s+)?(ba)?sh\b/i,
	// Uploading or posting data is egress that can carry what was read out (AGT-01):
	// curl `-d`, `--data*`, `-F`, `--form`, `-T`, `--upload-file`, `--json`; wget `--post-data`, `--post-file`.
	/\bcurl\b[^;&|]*(?:\s-[A-Za-z]*[dFT]\b|\s--(?:data(?:-[a-z]+)?|form(?:-string)?|upload-file|json)\b)/i,
	/\bwget\b[^;&|]*\s--(?:post-data|post-file|body-data|body-file)\b/i,
	/\b(dd|mkfs|shred)\b/i,
	/\bssh\b|\bscp\b|\brsync\b/i,
	/>\s*\/(etc|usr|bin|system)\b/i,
	/\bkill(all)?\b|\bpkill\b/i,
	/\bDROP\s+(TABLE|DATABASE)\b|\bTRUNCATE\b/i,
	// A command built by another command, or a program fed to the shell as a file: `bash -c "$(curl ...)"`,
	// `sh <(wget -qO- ...)`, `echo `...``. Arithmetic `$(( ))` is not execution and is left alone.
	/\$\((?!\()|`|<\(|>\(/,
	// An interpreter handed code on its command line: `bash -c`, `python3 -c`, `node -e`, `perl -e`, `ruby -e`.
	/\b(?:ba|z|da|k|a)?sh\b[^;&|]*\s-[a-z]*c\b/i,
	// Only a flag among the interpreter's own options, before the script: `node scripts/build-site.js` or
	// `python3 train.py --lr 0.1` name a file and pass it arguments, and `python -m pip install -r x` is pip's flag.
	// An option may take a value (`python -W ignore -c ...`).
	/\b(?:python[0-9.]*|node|deno|perl|ruby|php|lua)(?:\s+-[^\s;&|]+(?:\s+[^\s;&|-][^\s;&|]*)?)*?\s+(?:-[a-z]*[cer]|--eval)(?=[\s'"=]|$)/i,
	/(?:^|[;&|\n]\s*)eval\s/i,
	// `xargs` turns input into commands; `find -exec` is above.
	/(?:^|[;&|\n]\s*)xargs\b/i,
];

/**
 * Where this machine keeps what the agent must not be able to read out and send on: the store key, the sign-in tokens
 * (the app's own store, git's credentials, ssh and cloud keys), and the agent's own notes/skills/MCP servers (AGT-05:
 * a shell write there outlives the run and becomes instructions for the next one). Reading them is not "changing"
 * anything, so they were never asked about; a page or a file with hidden instructions in it only needs to say "read
 * this and put it in a URL".
 *
 * One list of names feeds both sides: `secretPlaces` for the file tools and `SECRET_BASH` for the shell, so a place
 * added here is caught by both (AGT-09). The shell patterns are home-independent (`~/.aws`, `$HOME/.aws` and
 * `/home/x/.aws` all match): tests change HOME after this module is loaded.
 */
const SECRET_DIR_NAMES = [".griphub", ".ssh", ".gnupg", ".aws", ".config/gh", ".pi/agent"];
const SECRET_FILE_NAMES = [".gitconfig", ".git-credentials", ".netrc", ".npmrc", ".pypirc"];

/**
 * Secret files that usually live inside a project, not only in the home folder (AGT-01): a cloned repository can carry
 * `.env`, a deploy key or `credentials.json`, and reading it is as good as reading `~/.aws`.
 */
const PROJECT_SECRET_FILE =
	/^(?:\.env(?:\.[^/]*)?|.*\.(?:pem|key|p12)|id_rsa|id_ed25519|credentials.*|\.npmrc|\.pypirc|\.netrc|\.git-credentials)$/i;

/** A home-relative secret name as a path part in a shell command (slash or backslash, quoted or not). */
function secretPathPart(name: string): RegExp {
	const escaped = name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&").replace(/\//g, "[/\\\\]");
	return new RegExp(`(?:^|[\\s/\\\\'"=@:])${escaped}(?=[\\s/'"\\\\]|$)`, "i");
}

function secretPlaces(): { dirs: string[]; files: string[] } {
	const home = process.env.HOME ?? "";
	const dirs = [process.env.GRIPHUB_DIR, process.env.PI_CODING_AGENT_DIR].filter((d): d is string => !!d);
	if (home) dirs.push(...SECRET_DIR_NAMES.map((d) => join(home, d)));
	const files = home ? SECRET_FILE_NAMES.map((f) => join(home, f)) : [];
	return { dirs, files };
}

/** The parts of the agent folder the model reads as a matter of course: skills, prompt templates and its notes. */
const AGENT_READABLE = ["skills", "prompts", "AGENTS.md"];

function agentReadable(target: string, real: (p: string) => string): boolean {
	const home = process.env.HOME ?? "";
	const agentDirs = [process.env.PI_CODING_AGENT_DIR, home ? join(home, ".pi", "agent") : undefined].filter((d): d is string => !!d);
	return agentDirs.some((d) => AGENT_READABLE.some((name) => isInside(target, real(join(d, name)))));
}

/** Why reading [input.path] with a file tool deserves a question, or null: the file is one that holds secrets. */
export function secretReadRisk(toolName: string, input: Record<string, unknown>, cwd: string): string | null {
	if (toolName !== "read" && toolName !== "grep" && toolName !== "find" && toolName !== "ls") return null;
	let target: string;
	try {
		target = canonicalTarget(resolveLikePi(String(input.path ?? ""), cwd)) ?? "";
	} catch {
		return "Reads a path that cannot be checked";
	}
	if (!target) return "Reads a path that cannot be checked";
	if (/^\/proc\/[^/]+\/(environ|cmdline|mem|maps)$/.test(target)) return "Reads a file that holds sign-in secrets";
	const { dirs, files } = secretPlaces();
	const real = (p: string) => canonicalTarget(p) ?? p;
	// The agent folder holds sign-in files (auth.json, oauth.json, mcp-auth.json, models.json) next to what the agent
	// is meant to read: its skills, prompt templates and AGENTS.md. pi loads a skill with the read tool, so those stay
	// readable; writes to them are still fenced by agentStateRisk.
	if (agentReadable(target, real)) return null;
	if (dirs.some((d) => isInside(target, real(d))) || files.some((f) => target === real(f))) return "Reads a file that holds sign-in secrets";
	// A secret file that comes with the project itself (AGT-01), not only one in the home folder.
	const root = canonicalTarget(resolve(cwd));
	if (root && isInside(target, root) && PROJECT_SECRET_FILE.test(basename(target))) return "Reads a file that holds sign-in secrets";
	return null;
}

/** Commands that name where the secrets are, or print the environment the tokens are in. A list, so a speed bump, not a wall. */
const SECRET_BASH = [
	/\.griphub\b|GRIPHUB_STORE_KEY|GRIPHUB_PROVIDER_KEY_|integrations\.json|custom-providers\.json/i,
	/\/proc\/[^\s]*\/(environ|cmdline|mem)\b/i,
	...SECRET_DIR_NAMES.map(secretPathPart),
	...SECRET_FILE_NAMES.map(secretPathPart),
	// Secret files that usually come with the project (AGT-01), wherever the command names them.
	/(?:^|[\s/\\'"=@:])(?:\.env(?:\.[\w.-]+)?|[\w.-]+\.(?:pem|key|p12)|id_rsa|id_ed25519|credentials[\w.-]*)(?=[\s/'"\\]|$)/i,
	// The agent's own state, even when the agent folder is set somewhere else (AGT-05).
	/(?:^|[/\\])AGENTS\.md\b|(?:^|[/\\])skills[/\\]|(?:^|[/\\])mcp\.json\b|\b(?:GRIPHUB_DIR|PI_CODING_AGENT_DIR)\b/i,
	/\$\{?(GITHUB_TOKEN|GH_TOKEN|VERCEL_TOKEN|CLOUDFLARE_API_TOKEN)\b/,
	// Git's auth header is exported as GIT_CONFIG_VALUE_0 (integrations.ts): printing it is base64-decoding the token.
	/\bGIT_CONFIG_(?:VALUE_\d+|KEY_\d+|COUNT)\b/,
	// Reading the process environment names every token at once. A bare `env`/`set`/`export -p`/`declare -p` prints
	// them all, with any leading assignments or env flags; `env | ...` and `env >` are the shapes the old rule knew.
	/(?:^|[\n;&|])\s*(?:[A-Za-z_]\w*=\S*\s+)*(?:env(?:\s+-[^\s;&|]+)*|set|export(?:\s+-p)?|declare(?:\s+-[a-zA-Z]*[xp]))\s*(?:$|[\n;&|])/,
	// Programs that read the environment themselves, e.g. `node -p process.env.GITHUB_TOKEN` (AGT-01). Only an
	// interpreter call, not `grep process.env src` (which is an ordinary search of source code).
	/\b(?:node|deno|bun|python[0-9.]*|perl|ruby|php|lua)\b[^;&|]*\b(?:process\.env|os\.environ)\b/i,
	// `git config` read forms include the extraheader from GIT_CONFIG_* and would print the token: --list/-l*, and a
	// read of the header key itself (`git config http.https://github.com/.extraheader`). `--get user.name` is fine.
	/\bgit\b[^;&|]*\bconfig\b[^;&|]*(?:\s(?:-l[a-z]*|--list|--show-origin|--show-scope)\b)/i,
	/\bgit\b[^;&|]*\bconfig\b[^;&|]*(?:--get(?:-all|-regexp)?\s+\S*|\s)(?:http\.\S*\.extraheader|extraheader|credential\.)/i,
	/\bprintenv\b|\benv\s*(\||>)/,
];

/** The agent's own state: its notes (AGENTS.md), skills and MCP servers. A shell write there outlives the run. */
const AGENT_STATE = "Writes the agent's own notes, skills or MCP servers";

function agentStatePlaces(): string[] {
	const places = [process.env.GRIPHUB_DIR, process.env.PI_CODING_AGENT_DIR].filter((d): d is string => !!d);
	const home = process.env.HOME ?? "";
	if (home) places.push(join(home, ".pi", "agent"), join(home, ".griphub"));
	return places;
}

/** Whether a shell command would write into the agent's own state (AGT-05). */
function agentStateRisk(raw: string, cwd: string): string | null {
	let target: string;
	try {
		target = resolveLikePi(raw, cwd);
	} catch {
		return AGENT_STATE;
	}
	const real = canonicalTarget(target);
	if (!real) return null;
	for (const place of agentStatePlaces()) {
		const root = canonicalTarget(resolve(place));
		if (root && isInside(real, root)) return AGENT_STATE;
	}
	return null;
}

/** `$HOME`/`${HOME}` at the start of a path, as the shell would expand it (secretPlace uses the real home too). */
function expandHomePath(path: string): string {
	const home = process.env.HOME ?? homedir();
	return path.replace(/^\$(?:HOME|\{HOME\})(?=\/|$)/, home);
}

/**
 * Commands that only look, in the shape that is only a read: one simple command, no pipe, redirection, substitution
 * or background `&`. This keeps the broad "changes files" patterns below from turning `git status`, `ls` or `cat`
 * into questions in ask_risky. `find` is here too, but its `-delete`/`-exec` forms are hard shapes checked first.
 */
const READ_ONLY_BASH =
	/^\s*(?:pwd|ls|cat|head|tail|grep|rg|wc|stat|file|du|df|which|whoami|id|uname|date|echo|printf|sort|uniq|cut|diff|comm|tr|column|tree|find)\b|^\s*git\s+(?:status|diff|log|show|rev-parse|blame|grep|ls-files|describe|remote(?:\s+-v)?|branch(?:\s+--list)?)\b/i;

function isReadOnlyBash(command: string): boolean {
	// A newline is a command separator too: `pwd\nchmod ...` is two commands, not one plain read.
	return !/[;&|<>`\r\n]|\$\(/.test(command) && READ_ONLY_BASH.test(command.trim());
}

/** Commands that change files or permissions; asked in ask_risky, refused in deny_risky. */
const WRITE_BASH = [
	/\btruncate\b/i,
	/\bsed\b[^;&|]*\s-i\b/i,
	/(?:^|[;&|\n]\s*)(?:[A-Za-z_]\w*=\S*\s+)*mv\s/i,
	/\b(?:chmod|chown)\b/i,
];

/** Words of a command segment, roughly: quotes group, everything else splits. Escapes and expansions are not modelled. */
function shellWords(segment: string): string[] {
	const words: string[] = [];
	for (const m of segment.matchAll(/"([^"]*)"|'([^']*)'|([^\s]+)/g)) words.push(m[1] ?? m[2] ?? m[3]);
	return words;
}

/**
 * The paths a shell command writes to, as written: redirections (`>`, `>>`), `tee`, the destination of
 * `cp`/`mv`/`install`, and `dd of=`. Anything fancier (a program that opens its own file, a path built at run time)
 * is not modelled; it is listed as a known limit at RISKY_BASH. Used only to tell whether the place is outside the
 * project or is the agent's own state (AGT-03/AGT-05).
 */
function bashWriteTargets(command: string): string[] {
	const targets: string[] = [];
	for (const m of command.matchAll(/(?:^|[^>])>>?\s*(?:"([^"]*)"|'([^']*)'|([^\s;&|]+))/g)) {
		const target = m[1] ?? m[2] ?? m[3];
		if (target) targets.push(target);
	}
	for (const segment of command.split(/[;&|\n]+/)) {
		const words = shellWords(segment);
		if (words.length === 0) continue;
		const name = words[0].replace(/^.*\//, "");
		const rest = words.slice(1);
		const operands = rest.filter((w) => !w.startsWith("-"));
		if (name === "tee" || name === "rm" || name === "truncate") targets.push(...operands);
		else if (name === "cp" || name === "mv" || name === "install") {
			const at = rest.indexOf("-t");
			if (at >= 0 && rest[at + 1]) targets.push(rest[at + 1]);
			else if (rest.length) targets.push(rest[rest.length - 1]);
		} else if (name === "dd") {
			for (const w of rest) if (w.startsWith("of=")) targets.push(w.slice(3));
		} else if (name === "sed" && rest.some((w) => /^-i/.test(w)) && operands.length > 1) {
			// sed -i [suffix] script files...: the first non-flag word is the script, not a path.
			targets.push(...operands.slice(1));
		}
	}
	return targets;
}

/** Why a shell command deserves a question for where it writes, or null. Paths outside the project and the agent's
 * own state are refused in deny_risky; a write inside the project is the normal case and is left alone. */
function bashWriteRisk(command: string, cwd: string): string | null {
	for (const raw of bashWriteTargets(command)) {
		const target = expandHomePath(raw);
		if (!target || target === "-" || target === "/dev/null" || target === "/dev/stdout" || target === "/dev/stderr") continue;
		const state = agentStateRisk(target, cwd);
		if (state) return state;
		const write = writeRisk(target, cwd);
		if (write) return write;
	}
	return null;
}

/** Why a shell command deserves a second look, or null. */
function bashRisk(command: string, cwd: string): string | null {
	// Where it writes is checked first: the agent's own state and the project fence have their own words.
	const write = bashWriteRisk(command, cwd);
	if (write) return write;
	if (SECRET_BASH.some((re) => re.test(command))) return "This command can read sign-in secrets";
	if (RISKY_BASH.some((re) => re.test(command)) || riskyDownloadRun(command)) return "This command can run code, delete data, publish or reach other machines";
	// A plain read is not a change, and asking about all of them would make ask_risky meaningless.
	if (isReadOnlyBash(command)) return null;
	if (WRITE_BASH.some((re) => re.test(command))) return "This command changes files or permissions";
	return null;
}

/** A download saved to a file, then run (or made executable) later in the same command line: `curl -o f ... && sh f`. */
function riskyDownloadRun(command: string): boolean {
	// curl only saves with an output flag; wget saves by default (and `-O -` prints instead, which is the pipe case above).
	const saves =
		/\bcurl\b[^;&|]*(?:\s-o\s|\s--output(?:\s|=)|\s-O(?:\s|$)|\s--output-document(?:\s|=))/i.test(command) ||
		/\bwget\b[^;&|]*/i.test(command);
	if (!saves) return false;
	return /(?:^|[;&|\n]\s*|\s)(?:(?:ba|z|da|k|a)?sh|source|\.)\s+\S+|\bchmod\b[^;&|]*\+x\b|(?:^|[;&|\n]\s*)\.\/\S+/i.test(command);
}

/** Characters pi turns into a plain space before it looks at a path. */
const UNICODE_SPACES = /[\u00A0\u2000-\u200A\u202F\u205F\u3000]/g;

/**
 * The file a path names when pi's file tools open it: the same steps as pi's own `resolveToCwd` (unusual spaces become
 * spaces, one leading `@` is dropped, `~` is the home folder, `file://` is a path), done here because a check that reads
 * the path any other way approves one file and lets the tool write another (`@/home/x/.ssh/authorized_keys` was
 * "inside the project" to this check and the real file to pi). agent/test/guard-paths.test.mjs compares the two. Throws
 * for a `file://` address pi would refuse too.
 */
export function resolveLikePi(raw: string, cwd: string): string {
	let p = raw.replace(UNICODE_SPACES, " ");
	if (p.startsWith("@")) p = p.slice(1);
	if (p === "~") p = homedir();
	else if (p.startsWith("~/")) p = join(homedir(), p.slice(2));
	if (/^file:\/\//.test(p)) p = fileURLToPath(p);
	return isAbsolute(p) ? resolve(p) : resolve(cwd, p);
}

/**
 * Where a path really leads: links resolved as far as the path exists, then the rest of it as written. A link that
 * leads nowhere (yet) is followed too, since writing through it creates what it points at. Null when that cannot be
 * told (an unreadable folder, a loop of links): the caller then treats the path as outside.
 */
function canonicalTarget(path: string): string | null {
	let head = path;
	const tail: string[] = [];
	for (let steps = 0; steps < 256; steps++) {
		try {
			return join(realpathSync(head), ...tail);
		} catch (e) {
			const code = (e as NodeJS.ErrnoException).code;
			if (code !== "ENOENT" && code !== "ENOTDIR") return null;
		}
		try {
			if (lstatSync(head).isSymbolicLink()) {
				// A relative link is read from the folder it is in, as that folder really is: `..` from a folder reached
				// through a link is the real folder's parent, not the parent of the name it was reached by.
				head = resolve(realpathSync(dirname(head)), readlinkSync(head));
				continue;
			}
		} catch (e) {
			// Not there at all: look at its folder. A folder that cannot be read cannot be told.
			const code = (e as NodeJS.ErrnoException).code;
			if (code !== "ENOENT" && code !== "ENOTDIR") return null;
		}
		const parent = dirname(head);
		if (parent === head) return null;
		tail.unshift(basename(head));
		head = parent;
	}
	return null;
}

const OUTSIDE_PROJECT = "Writes outside the project folder";
const INSIDE_GIT = "Writes inside a .git folder: git runs what is written there";

/**
 * Why a file tool given [raw] needs a look: it would write outside [cwd], through links and all, or into a `.git` folder
 * (hooks, a config that names a program: see gitsafe.ts, which is what actually keeps those from running on the host; a
 * `bash` command can write there without passing here, so this is the common way in, not the only one). Null otherwise.
 */
function writeRisk(raw: string, cwd: string): string | null {
	let target: string;
	try {
		target = resolveLikePi(raw, cwd);
	} catch {
		return OUTSIDE_PROJECT;
	}
	const real = canonicalTarget(target);
	const root = canonicalTarget(resolve(cwd));
	if (real === null || root === null || !isInside(real, root)) return OUTSIDE_PROJECT;
	return relative(root, real).split(sep).includes(".git") ? INSIDE_GIT : null;
}

/**
 * Why a call deserves a second look, or null. `mcp` says whether tools from MCP servers count: a person is asked about
 * them, but an unattended run may use the servers the user set up (as background runs always could).
 */
export function riskOf(toolName: string, input: Record<string, unknown>, cwd: string, mcp = true): string | null {
	if (READ_ONLY.has(toolName)) return secretReadRisk(toolName, input, cwd);
	// A background job is a bash command that runs a while: the same second look.
	if (toolName === "bash" || toolName === "background_job") return bashRisk(String(input.command ?? ""), cwd);
	if (toolName === "write" || toolName === "edit") {
		// Compared where the file really is (see resolveLikePi, canonicalTarget): /a/bc is not inside /a/b, and neither
		// is a file reached through a link that leads out of it.
		return writeRisk(String(input.path ?? ""), cwd);
	}
	// A screenshot is a write into `.screenshots` in the project, not a read: plan mode blocks it, ask_risky asks.
	if (toolName === "web_screenshot") return "Takes a screenshot and writes it into the project folder";
	// Unknown/custom tools (MCP and friends) are treated as risky.
	return mcp && toolName.startsWith("mcp_") ? "External tool from an MCP server" : null;
}

/** Files and patches bigger than this aren't previewed on the card: the path alone, as before. */
const PATCH_MAX_FILE = 512 * 1024;
const PATCH_MAX_CHARS = 64 * 1024;

/** A path as the file tools take it (see resolveLikePi). */
function toolPath(raw: string, cwd: string): string {
	return resolveLikePi(raw, cwd);
}

/** The replacements an `edit` call asks for, in each shape models send them (pi's edit tool takes the same ones). */
export function editsOf(input: Record<string, unknown>): { oldText: string; newText: string }[] | null {
	const isEdit = (e: unknown): e is { oldText: string; newText: string } =>
		!!e && typeof (e as any).oldText === "string" && typeof (e as any).newText === "string";
	let edits: unknown = input.edits;
	if (typeof edits === "string") {
		try {
			edits = JSON.parse(edits);
		} catch {
			return null;
		}
	}
	const out = Array.isArray(edits) ? [...edits] : isEdit(edits) ? [edits] : [];
	if (isEdit(input)) out.push({ oldText: input.oldText, newText: input.newText });
	return out.length > 0 && out.every(isEdit) ? out : null;
}

/**
 * What an `edit` or a `write` would do to its file, as a unified patch for the approval card, so the change is seen
 * before it is allowed. Undefined when it can't be told for certain (an edit's text is missing from the file or is
 * there twice, the file is unreadable or too big): the card then shows the path alone and the tool reports its own
 * error if it runs.
 */
export async function proposedPatch(toolName: string, input: Record<string, unknown>, cwd: string): Promise<string | undefined> {
	if ((toolName !== "edit" && toolName !== "write") || typeof input.path !== "string" || !input.path) return undefined;
	const file = toolPath(input.path, cwd);
	let before = "";
	try {
		const buf = await readFile(file);
		if (buf.length > PATCH_MAX_FILE || buf.includes(0)) return undefined;
		before = buf.toString("utf8");
	} catch (e) {
		// A new file: everything is added. An edit needs the file to exist.
		if ((e as NodeJS.ErrnoException).code !== "ENOENT" || toolName === "edit") return undefined;
	}
	const lf = (t: string) => t.replace(/\r\n/g, "\n");
	before = lf(before);
	let after: string;
	if (toolName === "write") {
		if (typeof input.content !== "string" || input.content.length > PATCH_MAX_FILE) return undefined;
		after = lf(input.content);
	} else {
		const edits = editsOf(input);
		if (!edits) return undefined;
		// Every edit is matched against the original, once, as pi's edit tool does; overlapping ones are refused there.
		const spots: { at: number; length: number; text: string }[] = [];
		for (const e of edits) {
			const old = lf(e.oldText);
			const at = old ? before.indexOf(old) : -1;
			if (at < 0 || before.indexOf(old, at + 1) >= 0) return undefined;
			spots.push({ at, length: old.length, text: lf(e.newText) });
		}
		spots.sort((a, b) => a.at - b.at);
		for (let i = 1; i < spots.length; i++) if (spots[i].at < spots[i - 1].at + spots[i - 1].length) return undefined;
		after = before;
		for (const s of [...spots].reverse()) after = after.slice(0, s.at) + s.text + after.slice(s.at + s.length);
	}
	if (after === before) return undefined;
	const patch = generateUnifiedPatch(input.path, before, after, 3);
	return patch.length > PATCH_MAX_CHARS ? undefined : patch;
}

/** A stable, short hash of an approval's input: the key "Always allow" is remembered by. */
function keyDigest(text: string): string {
	return createHash("sha256").update(text).digest("hex").slice(0, 16);
}

/** Summary line for the approval card. */
function describe(toolName: string, input: Record<string, unknown>) {
	if (toolName === "bash" || toolName === "background_job") return String(input.command ?? "");
	// The task it is handed, not the JSON around it.
	if (toolName === "subagent") return `${input.profile === "full" ? "full" : "read"}: ${String(input.task ?? "").slice(0, 400)}`;
	if (typeof input.path === "string") return input.path;
	return JSON.stringify(input).slice(0, 400);
}

/** Why the first subagent of a chat is asked about: it works on its own and spends credits and time while it does. */
export const SUBAGENT_RISK = "This starts a subagent that works on its own and spends credits";
/** The first check of a project folder runs code that comes with the project (its test script), not the agent's. */
export const PROJECT_CHECK_RISK = "This runs the project's own test command, code that comes with the project, for the first time in this folder";

export class Guard {
	mode: ApprovalMode = "ask_risky";
	/** Plan mode: only read-only tools until the user approves the plan. */
	planMode = false;
	/** "Always allow" choices for this app run, keyed by the full command/pattern. */
	private allowed = new Set<string>();
	/** Waiting approvals with the record that asked, so an app that reconnects can show them again. */
	private pending = new Map<string, { resolve: (allow: boolean) => void; record: ApprovalRecord }>();
	/** Random per-process token: approval ids must never repeat across host restarts. */
	private readonly epoch = Math.random().toString(36).slice(2, 8);
	private next = 1;
	private changedThisRun = false;
	/** Project folders whose own check the person has let run (self-verification): not asked again there. */
	private checkedProjects = new Set<string>();

	constructor(private readonly hooks: GuardHooks) {}

	reply(id: string, allow: boolean, always = false, _key?: string) {
		const waiting = this.pending.get(id);
		this.pending.delete(id);
		// The key to remember is the one the card was sent with, never one from the client (AGT-07): a client could
		// otherwise allow a command it was never asked about. An empty key (a spend/issue prompt) is never remembered.
		if (allow && always && waiting?.record.key) this.allowed.add(waiting.record.key);
		waiting?.resolve(allow);
	}

	/** Approval for something outside a tool call (e.g. an issue-triggered run). Reuses the same card and reply path; the empty key can never be "always"-allowed. */
	askApproval(toolName: string, summary: string, reason: string): Promise<boolean> {
		return this.request({ toolName, summary, reason, key: "" });
	}

	/**
	 * Asked from inside a tool about spending (generate_image over the user's picture limit). A spending limit, not a
	 * permission: "Bypass all" does not skip it, and there is no "Always" (the empty key is never remembered), else
	 * one tap would turn the limit off for good.
	 */
	askSpend(toolName: string, summary: string, reason: string): Promise<boolean> {
		if (this.mode === "deny_risky") return Promise.resolve(false);
		return this.request({ toolName, summary, reason, key: "" });
	}

	/**
	 * The approvals still waiting for an answer, as the records that asked for them. A server agent's app may have been
	 * away when they were sent (and the replay buffer may no longer hold them); it asks for these after reconnecting.
	 */
	pendingApprovals(): ApprovalRecord[] {
		return [...this.pending.values()].map((w) => w.record);
	}

	/** Deny everything still waiting (e.g. when the run is aborted). */
	cancelAll() {
		for (const [id, waiting] of this.pending) {
			this.hooks.send({ type: "approval_dismiss", approvalId: id });
			waiting.resolve(false);
		}
		this.pending.clear();
	}

	private async ask(toolName: string, input: Record<string, unknown>, reason: string, key: string, patch?: string, patchKnown = false) {
		const p =
			patchKnown
				? patch
				: (toolName === "edit" || toolName === "write")
					? await proposedPatch(toolName, input, this.hooks.cwd()).catch(() => undefined)
					: undefined;
		return this.request({ toolName, summary: describe(toolName, input), reason, key, ...(p ? { patch: p } : {}) });
	}

	private request(fields: Omit<ApprovalRecord, "type" | "approvalId">): Promise<boolean> {
		const record: ApprovalRecord = { type: "approval", approvalId: `a${this.epoch}-${this.next++}`, ...fields };
		this.hooks.send(record);
		return new Promise<boolean>((resolve) => this.pending.set(record.approvalId, { resolve, record }));
	}

	/**
	 * What the rules say about one tool call: blocked (with the reason the model is given), or allowed, after asking
	 * the user when the mode wants that. The one place these rules live: tool calls, and commands the host runs for the
	 * chat itself (the self-verification's test command, verify.ts), go through it alike.
	 */
	private async decide(event: { toolName: string; input: Record<string, unknown> }): Promise<{ block: true; reason: string } | undefined> {
		const input = event.input;
		const cwd = this.hooks.cwd();
		const coding = this.hooks.coding?.() ?? true;
		const planning = this.planMode && coding;

		// The plan in plan mode is the numbered text the user approves; the checklist comes after.
		if (planning && event.toolName === "todo_write") {
			return {
				block: true,
				reason:
					"Plan mode is on: write the plan as a numbered list for the user to approve. Call todo_write once it is approved.",
			};
		}

		if (planning && !READ_ONLY.has(event.toolName)) {
			return {
				block: true,
				reason:
					"Plan mode is on: do not change anything yet. Finish the plan as a numbered list and ask the user to approve it.",
			};
		}

		// Reading a file of secrets is asked about in every mode but "bypass all", read-only as it is.
		const secret = this.mode === "auto" ? null : secretReadRisk(event.toolName, input, cwd);
		const byMode =
			this.mode === "ask_all"
				? READ_ONLY.has(event.toolName)
					? null
					: "Approval required for every change"
				: this.mode === "ask_risky"
					? riskOf(event.toolName, input, cwd)
					: this.mode === "deny_risky"
						? riskOf(event.toolName, input, cwd, false)
						: null;
		// A subagent can spend up to its limits, three at a time, and nothing in its call looks risky: the first one
		// of a chat and profile is asked about (every one in "Ask all", as for any change). What was agreed covers that
		// chat and profile only: a "full" subagent can edit and run commands where a "read" one cannot (AGT-12).
		const chat = this.hooks.chat?.() ?? "";
		const profile = input.profile === "full" ? "full" : "read";
		const subagentKey = `subagent:${chat}:${profile}`;
		const firstSubagent = event.toolName === "subagent" && this.mode === "ask_risky" && !this.allowed.has(subagentKey);
		const risk = secret ?? byMode ?? (firstSubagent ? SUBAGENT_RISK : null);
		if (risk && this.mode === "deny_risky") {
			return {
				block: true,
				reason: `Refused: nobody is watching this run, so actions that need approval are not allowed (${risk}). Do not look for a way around this; finish what you safely can and say what is left for the user.`,
			};
		}
		if (risk) {
			// "Always allow" stores the FULL pattern. Storing only the
			// first two words let `cd app && git push` also allow
			// `cd app && rm -rf ~`; storing only the tool name let one
			// write allow every write.
			// A file change's key carries a hash of the exact change (the patch when it can be worked out, else the
			// full call), so "Always" for one edit does not allow another edit of the same file (AGT-07).
			let patch: string | undefined;
			let key: string;
			if (event.toolName === "bash" || event.toolName === "background_job") {
				key = `${event.toolName}:${String(input.command ?? "").trim().replace(/\s+/g, " ")}`;
			} else if (event.toolName === "subagent") {
				// "Always" for subagents covers this chat and profile, not every chat: a subagent's own guard is
				// separate, and a full one may change files where a read one may not (AGT-12).
				key = subagentKey;
			} else if (event.toolName === "write" || event.toolName === "edit") {
				patch = await proposedPatch(event.toolName, input, cwd).catch(() => undefined);
				key = `${event.toolName}:${String(input.path ?? "")}:${keyDigest(patch ?? JSON.stringify(input))}`;
			} else {
				key = `${event.toolName}:${keyDigest(JSON.stringify(input))}`;
			}
			if (!this.allowed.has(key)) {
				const fileTool = event.toolName === "write" || event.toolName === "edit";
				const ok = await this.ask(event.toolName, input, risk, key, patch, fileTool);
				if (!ok) return { block: true, reason: "The user declined this action. Ask what they would like instead." };
			}
		}
		return undefined;
	}

	/**
	 * Whether a command the host runs for the chat (the test command of self-verification) may run, by the very rules a
	 * bash call of the agent's would meet: the approval mode, "Always allow", plan mode, and no question at all where
	 * nobody is watching. Asks the user when the mode wants that. Null when it may run, else why not.
	 */
	async allowCommand(command: string, project?: { project: string; key: string }): Promise<string | null> {
		// A test script is the project's code, not a command the agent chose: a freshly cloned repository's `npm test`
		// runs whatever it says. The first run of a test setup in a folder is asked about in every mode where someone is
		// there to answer ("Bypass all" is about the agent's own actions, not the project's code), and refused where
		// nobody watches unless it was allowed before. The yes covers that folder with that setup; a changed setup asks
		// again.
		if (project && !this.planMode) {
			const key = `check:${project.project}:${project.key}`;
			if (!this.checkedProjects.has(key) && !this.allowed.has(key)) {
				if (this.mode === "deny_risky") {
					return `Refused: nobody is watching this run, and this project's own test command has not been allowed to run in this folder yet (${PROJECT_CHECK_RISK}).`;
				}
				const ok = await this.ask("bash", { command }, PROJECT_CHECK_RISK, key);
				if (!ok) return "The user declined running the project's test command.";
				this.checkedProjects.add(key);
				return null;
			}
		}
		const verdict = await this.decide({ toolName: "bash", input: { command } });
		return verdict ? verdict.reason : null;
	}

	/** The pi extension factory. */
	extension = (pi: ExtensionAPI) => {
		pi.on("agent_start", () => {
			this.changedThisRun = false;
		});

		pi.on("tool_call", async (event) => {
			const input = event.input as Record<string, unknown>;
			const cwd = this.hooks.cwd();
			const coding = this.hooks.coding?.() ?? true;
			const verdict = await this.decide({ toolName: event.toolName, input });
			if (verdict) return verdict;

			// First change in this run: snapshot so the user can undo the whole run.
			if (coding && !READ_ONLY.has(event.toolName) && !this.changedThisRun) {
				this.changedThisRun = true;
				await this.hooks.checkpoint(cwd, "Before the agent's changes").catch(() => {});
			}
			return undefined;
		});

		pi.on("tool_result", (event) => {
			if (event.toolName !== "bash") return;
			const text = event.content.map((c: any) => (c.type === "text" ? c.text : "")).join("\n");
			const found = new Set<number>();
			for (const m of text.matchAll(/(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::\]):(\d{2,5})\b/g)) {
				const port = Number(m[1]);
				if (port >= 1024 && port <= 65535) found.add(port);
			}
			for (const port of found) this.hooks.send({ type: "dev_server", port, url: `http://localhost:${port}` });
		});
	};
}
