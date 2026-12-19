/**
 * Accounts, repositories, SSH and deploy targets for the GripHub AI Agent app.
 *
 * Credentials live in <agentDir>/griphub/integrations.json (app-private
 * storage) and are exported into the host's environment, so the agent's own
 * shell can use them too (git push, curl the GitHub API, deploy).
 */

import { spawn, spawnSync } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { chmodSync, copyFileSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join, relative } from "node:path";
import { Cloudflare, type CloudflareAccount } from "./cloudflare.js";
import { assertRepoConfigSafe, gitEnv, SAFE_GIT_FLAGS } from "./gitsafe.js";
import { configureDns, validateCustomDohUrl, type DnsMode } from "./dns.js";
import { maskKey, parseKeys } from "./keyring.js";
import { checkConfig, type NotifyConfig } from "./notify.js";
import { readSecureJson, writeSecureJson } from "./secure.js";
import { isObject } from "./state.js";

export interface SshHost {
	id: string;
	name: string;
	host: string;
	port: number;
	user: string;
	/** Default remote directory for deploys. */
	path?: string;
	/**
	 * The host's public key (the `ssh-ed25519 AAAA…` line), read from the host when it was saved and written to
	 * ~/.ssh/griphub_known_hosts. Absent only for a host saved before keys were pinned; it is read on its next use.
	 */
	hostKey?: string;
}

/**
 * A GitHub sign-in. Device-flow tokens from a GitHub App expire (8 hours) and
 * come with a refresh token (6 months); OAuth App tokens and pasted tokens
 * carry no expiry here. `expired` is set when GitHub rejected the token and it
 * could not be refreshed: the account stays listed so the app can ask the
 * user to sign in again instead of failing with a bare 401.
 */
interface GithubAccount {
	token: string;
	login: string;
	name: string | null;
	email: string;
	avatarUrl: string;
	refreshToken?: string;
	/** Epoch ms; absent when the token does not expire. */
	expiresAt?: number;
	refreshExpiresAt?: number;
	/** The Client ID the token was issued to; refreshing must use the same one. */
	clientId?: string;
	expired?: boolean;
}

/** What the device flow's token endpoint returns besides the access token. */
interface GithubGrant {
	refresh_token?: unknown;
	expires_in?: unknown;
	refresh_token_expires_in?: unknown;
}

/** Refresh this long before the access token runs out, so a long git push never starts on a dying token. */
const GITHUB_REFRESH_MARGIN_MS = 30 * 60_000;

/** Raised when GitHub no longer accepts the sign-in; the app shows "sign in again". */
/** Picture limits when the user set none. Kept in step with the app (lib/agent/integrations.dart). */
export const IMAGE_DEFAULTS = {
	imageModel: "auto",
	imageAutoCredits: 10,
	imageMaxPerCall: 4,
	imageDailyCredits: 50,
	imageOverLimit: "ask" as "ask" | "cheapest" | "refuse",
	imageAgentTool: true,
	imageUnattended: false,
};

/** The most pictures one call may ever make, whatever the setting says. */
export const IMAGE_MAX_PER_CALL_CAP = 8;

export type ImageSettings = typeof IMAGE_DEFAULTS;

/** The picture settings in force (defaults filled in). */
export function imageSettings(s: AppSettings): ImageSettings {
	return {
		imageModel: (s.imageModel ?? "").trim() || IMAGE_DEFAULTS.imageModel,
		imageAutoCredits: s.imageAutoCredits ?? IMAGE_DEFAULTS.imageAutoCredits,
		imageMaxPerCall: s.imageMaxPerCall ?? IMAGE_DEFAULTS.imageMaxPerCall,
		imageDailyCredits: s.imageDailyCredits ?? IMAGE_DEFAULTS.imageDailyCredits,
		imageOverLimit: s.imageOverLimit ?? IMAGE_DEFAULTS.imageOverLimit,
		imageAgentTool: s.imageAgentTool ?? IMAGE_DEFAULTS.imageAgentTool,
		imageUnattended: s.imageUnattended ?? IMAGE_DEFAULTS.imageUnattended,
	};
}

/** Refuses picture settings that would break the limits (a negative cap, a count of 0, an unknown mode). */
function checkImageSettings(s: AppSettings) {
	const credits = (v: unknown) => typeof v === "number" && Number.isFinite(v) && v >= 0 && v <= 100_000;
	if (s.imageAutoCredits !== undefined && !credits(s.imageAutoCredits)) {
		throw new Error("The picture approval limit must be 0 (always ask) or a positive number of credits");
	}
	if (s.imageDailyCredits !== undefined && !credits(s.imageDailyCredits)) {
		throw new Error("The daily picture limit must be 0 (no limit of its own) or a positive number of credits");
	}
	if (
		s.imageMaxPerCall !== undefined &&
		!(typeof s.imageMaxPerCall === "number" && Number.isInteger(s.imageMaxPerCall) && s.imageMaxPerCall >= 1 && s.imageMaxPerCall <= IMAGE_MAX_PER_CALL_CAP)
	) {
		throw new Error(`Pictures per request must be a whole number from 1 to ${IMAGE_MAX_PER_CALL_CAP}`);
	}
	if (s.imageOverLimit !== undefined && !["ask", "cheapest", "refuse"].includes(s.imageOverLimit)) {
		throw new Error("Unknown choice for what happens over the picture limits");
	}
	if (s.imageModel !== undefined && (typeof s.imageModel !== "string" || s.imageModel.length > 200)) {
		throw new Error("Invalid default image model");
	}
	for (const k of ["imageAgentTool", "imageUnattended"] as const) {
		if (s[k] !== undefined && typeof s[k] !== "boolean") throw new Error(`${k} must be on or off`);
	}
}

export class GithubAuthError extends Error {
	readonly code = "github_auth_expired";
	constructor() {
		super("GitHub sign-in expired or was revoked. Sign in to GitHub again in Accounts.");
	}
}

interface Store {
	github?: GithubAccount;
	vercel?: { token: string; username: string };
	cloudflare?: { token: string; accounts: CloudflareAccount[]; accountId: string };
	sshHosts: SshHost[];
	settings?: AppSettings;
}

export interface AppSettings {
	dns: DnsMode;
	dnsUrl?: string;
	/** Search API keys, one per line (several are used in turn). */
	braveKey?: string;
	tavilyKey?: string;
	s1Key?: string;
	/** Which Search1API features the agent uses; unset means on. */
	s1Search?: boolean;
	s1Crawl?: boolean;
	s1Screenshot?: boolean;
	/** TinyFish Search key; unset means the engine is skipped, never an error. */
	tinyfishKey?: string;
	/** Whether the agent uses TinyFish Search; unset means on. */
	tinyfishSearch?: boolean;
	/** GripHub Router search backends (OpenAI Responses + Anthropic Messages); unset means on. */
	openaiSearch?: boolean;
	anthropicSearch?: boolean;
	/** Dedicated search models for the router backends; unset means the defaults below. */
	openaiSearchModel?: string;
	anthropicSearchModel?: string;
	/** Per-project web_search toggle, keyed by project path; absent means on. */
	projectSearch?: Record<string, boolean>;
	/** Per-backend switches for the keyed search tools; unset means on. */
	braveSearch?: boolean;
	tavilySearch?: boolean;
	/** Agent shell in the Linux container; unset means on whenever it is installed. */
	containerShell?: boolean;
	/** Server only: the phone's time zone ("Etc/GMT-7"), so schedules run at the user's hours, not the server's (UTC). */
	timeZone?: string | null;
	/** When the agent must ask before acting (see guard.ts). */
	approvalMode?: "ask_all" | "ask_risky" | "auto";
	/** Subagent limits, global for all subagents (see subagent.ts); 0 = no limit. */
	subagentCreditLimit?: number;
	subagentMinutesLimit?: number;
	/** Approval mode for subagents; unset = follow the chat's approvalMode. */
	subagentApprovalMode?: "ask_all" | "ask_risky" | "auto";
	/** Subagent notification toggles; unset = on. */
	subagentNotifyDone?: boolean;
	subagentNotifyFailed?: boolean;
	subagentNotifyApproval?: boolean;
	/** Ongoing "subagent running" notification while subagents of other chats work; unset = on. */
	subagentNotifyRunning?: boolean;
	/**
	 * Push notifications through ntfy while the app is closed (server agent only; notify.ts). Off until the user turns
	 * them on; the app makes the random topic. An empty url means https://ntfy.sh.
	 */
	notify?: { enabled?: boolean; url?: string; topic?: string };
	/** Tried in order when the current model errors out (rate limits, outages). */
	fallbackModels?: { provider: string; model: string }[];
	/**
	 * Smart router (smartrouter.ts): whether chats may be set to "Otomatis (Pintar)"; unset = on. Off stops it in every
	 * chat (each keeps the model it had last). [smartRouterBlocked] lists model ids it must never pick.
	 */
	smartRouter?: boolean;
	smartRouterBlocked?: string[];
	/**
	 * Vision translator (visiontranslate.ts), for pictures sent to a model that cannot read them: "auto" reads them
	 * with a vision model, "ask" asks before the first paid reading in a chat, "off" refuses the picture. Unset = auto.
	 * [visionTranslatorModel]: the user's own translator (wins when it qualifies); unset = the cheapest approved.
	 * [visionTranslatorAllowed]: the approved translators (quality floor); unset = the default from the metadata.
	 */
	visionTranslator?: "auto" | "ask" | "off";
	/**
	 * Self-verification (verify.ts): a coding task that changed files is checked by the project's tests before the
	 * agent may close it. Unset = on. [verifyRounds]: fix rounds after a failure (unset = 3). [verifyAlways]: check
	 * tasks that changed nothing too (unset = off). [projectVerify]: the command per project folder the user set.
	 */
	verify?: boolean;
	/**
	 * Agent memory (memory.ts): whether chats start with what the agent remembers and may propose more; unset = on.
	 * [memoryBudget]: the most tokens of memory a chat starts with (unset = memory.ts DEFAULT_BUDGET).
	 */
	memory?: boolean;
	memoryBudget?: number;
	verifyRounds?: number;
	verifyAlways?: boolean;
	projectVerify?: Record<string, string>;
	visionTranslatorModel?: string;
	visionTranslatorAllowed?: string[];
	/** Daily spend cap in GripHub credits; prompts are refused once reached. 0 or unset = none. */
	dailyBudget?: number;
	/**
	 * Picture making (image.ts), with limits of its own inside the daily budget. Unset means the defaults in
	 * IMAGE_DEFAULTS. imageModel "auto" picks the cheapest image model by the live rates.
	 */
	imageModel?: string;
	/** Credits one request of the agent may spend on pictures without asking; 0 = always ask. */
	imageAutoCredits?: number;
	/** Pictures one call may make. */
	imageMaxPerCall?: number;
	/** Credits a day for pictures; 0 = no cap of their own (the daily budget still applies). */
	imageDailyCredits?: number;
	/** Over a limit: ask the user, use the cheapest model instead (when that fits), or refuse. */
	imageOverLimit?: "ask" | "cheapest" | "refuse";
	/** Whether the agent has the generate_image tool at all; unset = on. */
	imageAgentTool?: boolean;
	/** Whether runs nobody watches (scheduled tasks, a server's runs) may make pictures; unset = off. */
	imageUnattended?: boolean;
	/**
	 * Summarize the chat once its context passes this many tokens (host.ts capContext), on models whose own limit is
	 * larger: every request re-reads the whole context, so a 1M-token model would otherwise pay for ~850k tokens a
	 * request before pi compacts it. Unset means the default share of the model's window (COMPACT_AT_SHARE, but never
	 * under COMPACT_AT_DEFAULT); 0 leaves it to pi (near the model's limit).
	 */
	compactAt?: number;
	/**
	 * GitHub OAuth App Client ID for the device flow, entered in
	 * Settings (Accounts). Sets the Client ID without a rebuild:
	 * create your own OAuth App (Device Flow enabled) and paste its
	 * Client ID here. The ID is public; there is no secret. Empty
	 * means GitHub login is not configured.
	 */
	githubClientId?: string;
}

const DEFAULT_SETTINGS: AppSettings = { dns: "cloudflare" };
/** A server resolves names itself: no ISP block pages to get around, and DoH would only add a hop. */
const SERVER_DEFAULT_SETTINGS: AppSettings = { dns: "system" };

/**
 * With no limit set, a chat is summarized once it fills this share of the model's window (host.ts capContext): room
 * enough that a summary is rarely met, while a request never re-reads the better part of a very large window.
 */
export const COMPACT_AT_SHARE = 0.65;

/**
 * The least a default limit can be, in tokens (and the default itself when the model's window is unknown). A flat
 * share alone would summarize a 200k model at 130k, more eagerly than before this default followed the window; under
 * this floor the chat is left to pi, which compacts near the model's own limit anyway.
 */
export const COMPACT_AT_DEFAULT = 300_000;

/**
 * The context limit in force for a model whose window is [contextWindow] tokens: the user's own ([compactAt]; 0 turns
 * the host's summaries off), or the default share of the window, never under the floor. Models at or under the floor
 * are left to pi either way: capContext only acts when the window is larger than the limit.
 */
export function compactLimit(compactAt: number | undefined, contextWindow: number | undefined): number {
	if (typeof compactAt === "number" && compactAt >= 0) return compactAt;
	return Math.max(COMPACT_AT_DEFAULT, Math.round(((contextWindow ?? 0) * COMPACT_AT_SHARE) / 1_000) * 1_000);
}

/** Where pushes go when the user turned them on without naming a server. */
export const NTFY_DEFAULT_URL = "https://ntfy.sh";

export interface IntegrationsOptions {
	/** The host runs as a server agent (server_agent.md). */
	server?: boolean;
	/** On a server: the `box` launcher when the rootless container is set up, else null (commands run on the server). */
	boxScript?: () => string | null;
	/** Test hook: the host's public key line for host:port (the default runs ssh-keyscan over the network). */
	sshKeyscan?: (host: string, port: number) => Promise<string | null>;
}

/** Optional build-time override for the GitHub OAuth App Client ID (device flow enabled). Public by design; no secret is used. Empty means not configured. */
const GITHUB_CLIENT_ID = process.env.GRIPHUB_GITHUB_CLIENT_ID ?? "";

/** Line output, plus an optional channel for structured CI progress. */
export type Log = ((line: string) => void) & { ci?: (snapshot: CiSnapshot) => void };

export interface CiStep {
	name: string;
	status: string;
	conclusion: string | null;
}
export interface CiJob extends CiStep {
	steps: CiStep[];
}
export interface CiRun extends CiStep {
	id: string;
	url: string | null;
	jobs: CiJob[];
}
export interface CiSnapshot {
	provider: "github" | "vercel" | "cloudflare";
	runs: CiRun[];
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const FAILED = new Set(["failure", "cancelled", "timed_out", "startup_failure", "action_required"]);

export type KeyService = "brave" | "tavily" | "s1" | "tinyfish";
const KEY_FIELD = { brave: "braveKey", tavily: "tavilyKey", s1: "s1Key", tinyfish: "tinyfishKey" } as const;

/**
 * A sign-in with a code that is under way (GitHub's device flow). The HOST waits for the approval, not the app: the app
 * used to poll, so leaving the app, locking the screen or cancelling the wait before the user had approved on github.com
 * ended the polling for good, the code expired after 15 minutes and no token was ever saved. On a server the host also
 * outlives the app's connection, so an approval given later still completes the sign-in.
 */
interface DeviceFlow {
	deviceCode: string;
	userCode: string;
	verificationUri: string;
	expiresAt: number;
	/** Seconds between polls: GitHub's, raised when it says to slow down. */
	interval: number;
	status: "pending" | "done" | "expired" | "denied" | "error";
	error?: string;
	/** The token GitHub gave once the user approved. The code is spent then, so a failed sign-in retries with this. */
	grant?: Record<string, unknown> & { access_token: string };
	loginFailures: number;
	timer?: NodeJS.Timeout;
}

/** What one question to GitHub's token endpoint came to. */
type DeviceExchange =
	| { status: "grant"; grant: Record<string, unknown> & { access_token: string } }
	| { status: "pending" }
	| { status: "slow_down"; interval?: number }
	| { status: "expired" }
	| { status: "denied" }
	| { status: "error"; error: string };

/** Failed sign-ins with a token GitHub has already given, before the flow stops and says so. */
const DEVICE_LOGIN_ATTEMPTS = 5;

export class Integrations {
	private store: Store = { sshHosts: [] };
	private readonly file: string;
	private readonly home: string;

	constructor(
		agentDir: string,
		private readonly workspace: string,
		private readonly options: IntegrationsOptions = {},
	) {
		const dir = join(agentDir, "griphub");
		mkdirSync(dir, { recursive: true });
		this.file = join(dir, "integrations.json");
		this.home = process.env.HOME ?? agentDir;
		// Encrypted at rest when the Keystore key is available (see secure.ts).
		this.store = { sshHosts: [], ...readSecureJson<Partial<Store>>(this.file, {}, (v) => isObject(v) && (v.sshHosts === undefined || Array.isArray(v.sshHosts))) };
		this.exportEnv();
		this.applySettings();
		this.removeLegacyGitHeader();
	}

	/**
	 * A version before SECR-03 wrote the Basic header into ~/.gitconfig. Startup clears it (the header now comes from
	 * the environment, from the store), so an upgrade does not leave the old copy on disk until the next sign-in.
	 */
	private removeLegacyGitHeader() {
		const file = join(this.home, ".gitconfig");
		if (!existsSync(file)) return;
		try {
			// Only pay for git when the old header is actually there (it is named in the [http "https://github.com/"] section).
			if (!/^\s*extraheader\s*=/m.test(readFileSync(file, "utf8"))) return;
			// Synchronous: a fire-and-forget git next to a sign-in would race it for the config lock.
			spawnSync("git", ["config", "--global", "--unset-all", "http.https://github.com/.extraheader"], {
				cwd: this.home,
				stdio: "ignore",
				timeout: 10_000,
			});
		} catch {
			// No readable config, or git is not there to ask: the next sign-in clears it instead.
		}
	}

	get settings(): AppSettings {
		return { ...(this.options.server ? SERVER_DEFAULT_SETTINGS : DEFAULT_SETTINGS), ...this.store.settings };
	}

	/** Where to send pushes, or null while they are off or not set up. */
	notifyConfig(): NotifyConfig | null {
		const n = this.settings.notify;
		if (n?.enabled !== true || !n.topic) return null;
		return { url: n.url || NTFY_DEFAULT_URL, topic: n.topic };
	}

	/** Keys are write-only from the app's point of view: it only sees their last four characters. */
	publicSettings() {
		const { dns, dnsUrl, braveKey, tavilyKey, s1Key, tinyfishKey, approvalMode, fallbackModels, dailyBudget, subagentCreditLimit, subagentMinutesLimit, subagentApprovalMode, subagentNotifyDone, subagentNotifyFailed, subagentNotifyApproval, subagentNotifyRunning } = this.settings;
		const masked = (text?: string) => parseKeys(text).map(maskKey);
		return {
			dns,
			dnsUrl: dnsUrl ?? null,
			braveKey: !!braveKey,
			tavilyKey: !!tavilyKey,
			keys: { brave: masked(braveKey), tavily: masked(tavilyKey), s1: masked(s1Key), tinyfish: masked(tinyfishKey) },
			s1Search: this.settings.s1Search ?? true,
			s1Crawl: this.settings.s1Crawl ?? true,
			s1Screenshot: this.settings.s1Screenshot ?? true,
			tinyfishSearch: this.settings.tinyfishSearch ?? true,
			openaiSearch: this.settings.openaiSearch ?? true,
			anthropicSearch: this.settings.anthropicSearch ?? true,
			openaiSearchModel: this.settings.openaiSearchModel ?? "gpt-5.6-luna",
			anthropicSearchModel: this.settings.anthropicSearchModel ?? "claude-haiku-5.5",
			projectSearch: this.settings.projectSearch ?? {},
			braveSearch: this.settings.braveSearch ?? true,
			tavilySearch: this.settings.tavilySearch ?? true,
			approvalMode: approvalMode ?? "ask_risky",
			fallbackModels: fallbackModels ?? [],
			smartRouter: this.settings.smartRouter ?? true,
			smartRouterBlocked: (this.settings.smartRouterBlocked ?? []).filter((id) => typeof id === "string" && id),
			visionTranslator: this.settings.visionTranslator ?? "auto",
			verify: this.settings.verify ?? true,
			memory: this.settings.memory ?? true,
			memoryBudget: this.settings.memoryBudget ?? 600,
			verifyRounds: this.settings.verifyRounds ?? 3,
			verifyAlways: this.settings.verifyAlways ?? false,
			projectVerify: this.settings.projectVerify ?? {},
			visionTranslatorModel: this.settings.visionTranslatorModel ?? null,
			visionTranslatorAllowed: this.settings.visionTranslatorAllowed ?? null,
			dailyBudget: dailyBudget ?? 0,
			...imageSettings(this.settings),
			// Null while the user set nothing: the limit then follows the open chat's model (compactLimit). An app too old
			// to know the share shows its old default instead, which only mislabels the row. The floor is the fallback.
			compactAt: this.settings.compactAt ?? null,
			compactAtShare: COMPACT_AT_SHARE,
			compactAtFloor: COMPACT_AT_DEFAULT,
			// Public by design (an OAuth App's Client ID is no secret). It was left out, so the app never showed the one
			// saved, and said "built-in" for a build that has none.
			githubClientId: (this.settings.githubClientId ?? "").trim(),
			githubClientIdBuiltIn: !!GITHUB_CLIENT_ID,
			subagentCreditLimit: subagentCreditLimit ?? 50,
			subagentMinutesLimit: subagentMinutesLimit ?? 30,
			subagentApprovalMode: subagentApprovalMode ?? approvalMode ?? "ask_risky",
			// False while subagents follow the chat's approval mode (no override saved).
			subagentApprovalOverride: subagentApprovalMode != null,
			subagentNotifyDone: subagentNotifyDone ?? true,
			subagentNotifyFailed: subagentNotifyFailed ?? true,
			subagentNotifyApproval: subagentNotifyApproval ?? true,
			subagentNotifyRunning: subagentNotifyRunning ?? true,
			// The topic is shown to its owner so they can subscribe to it; it is not a credential for anything else.
			notify: { enabled: this.settings.notify?.enabled === true, url: this.settings.notify?.url || NTFY_DEFAULT_URL, topic: this.settings.notify?.topic ?? null },
		};
	}

	updateSettings(patch: Partial<AppSettings>) {
		if (patch.notify) {
			const merged = { ...this.settings.notify, ...patch.notify };
			const problem = checkConfig({ url: merged.url || NTFY_DEFAULT_URL, topic: merged.topic });
			// Turning them off never needs a valid address.
			if (merged.enabled === true && problem) throw new Error(`Notifications: ${problem}`);
			patch = { ...patch, notify: merged };
		}
		const next: AppSettings = { ...this.settings };
		for (const [k, v] of Object.entries(patch)) {
			if (v === undefined) continue;
			(next as any)[k] = v === "" || v === null ? undefined : v;
		}
		// Validate a custom DoH URL before it is saved: a malformed URL must
		// be rejected with an error here, not stored and then silently
		// ignored (or worse, crash the host) on the next boot.
		if (patch.dns !== undefined || patch.dnsUrl !== undefined) {
			if (next.dns === "custom") {
				const err = validateCustomDohUrl(next.dnsUrl ?? "");
				if (err) throw new Error(`Invalid custom DoH URL: ${err}`);
			}
		}
		// Subagent limits: 0 means no limit; anything else must be a positive number
		// (whole minutes). A bad value would otherwise stop every subagent at once.
		const limit = (v: unknown, whole: boolean) =>
			typeof v === "number" && Number.isFinite(v) && v >= 0 && (!whole || Number.isInteger(v));
		if (next.subagentCreditLimit !== undefined && !limit(next.subagentCreditLimit, false)) {
			throw new Error("The subagent cost limit must be 0 (no limit) or a positive number");
		}
		if (next.subagentMinutesLimit !== undefined && !limit(next.subagentMinutesLimit, true)) {
			throw new Error("The subagent time limit must be 0 (no limit) or a whole number of minutes");
		}
		checkImageSettings(next);
		if (next.smartRouter !== undefined && typeof next.smartRouter !== "boolean") throw new Error("Smart router is on or off");
		if (next.smartRouterBlocked !== undefined) {
			if (!Array.isArray(next.smartRouterBlocked) || next.smartRouterBlocked.some((id) => typeof id !== "string" || !id.trim())) {
				throw new Error("The smart router's blocked list holds model ids");
			}
			next.smartRouterBlocked = [...new Set(next.smartRouterBlocked.map((id) => id.trim()))];
		}
		if (next.verify !== undefined && typeof next.verify !== "boolean") throw new Error("Self-verification is on or off");
		if (next.memory !== undefined && typeof next.memory !== "boolean") throw new Error("Memory is on or off");
		if (next.memoryBudget !== undefined && !(Number.isInteger(next.memoryBudget) && next.memoryBudget >= 100 && next.memoryBudget <= 8000)) {
			throw new Error("The memory budget is a whole number of tokens from 100 to 8000");
		}
		if (next.verifyAlways !== undefined && typeof next.verifyAlways !== "boolean") throw new Error("Self-verification is on or off");
		if (next.verifyRounds !== undefined && !(Number.isInteger(next.verifyRounds) && next.verifyRounds >= 0 && next.verifyRounds <= 20)) {
			throw new Error("Fix rounds are a whole number from 0 to 20");
		}
		if (next.projectVerify !== undefined) {
			const pv = next.projectVerify;
			if (!pv || typeof pv !== "object" || Array.isArray(pv) || Object.values(pv).some((c) => typeof c !== "string")) {
				throw new Error("A project's verification command is text");
			}
			// An empty command removes the project's own and goes back to the detected one.
			next.projectVerify = Object.fromEntries(Object.entries(pv).map(([k, v]) => [k, v.trim()]).filter(([, v]) => v));
		}
		if (next.visionTranslator !== undefined && !["auto", "ask", "off"].includes(next.visionTranslator)) {
			throw new Error("The vision translator is automatic, ask first, or off");
		}
		if (next.visionTranslatorModel !== undefined && (typeof next.visionTranslatorModel !== "string" || !next.visionTranslatorModel.trim())) {
			throw new Error("The vision translator is a model id");
		}
		if (next.visionTranslatorAllowed !== undefined) {
			if (!Array.isArray(next.visionTranslatorAllowed) || next.visionTranslatorAllowed.some((id) => typeof id !== "string" || !id.trim())) {
				throw new Error("The approved vision translators are model ids");
			}
			next.visionTranslatorAllowed = [...new Set(next.visionTranslatorAllowed.map((id) => id.trim()))];
		}
		// 0 turns the host's summaries off (pi's own stay); anything else must be a sane token count.
		if (next.compactAt !== undefined && !(typeof next.compactAt === "number" && Number.isInteger(next.compactAt) && next.compactAt >= 0)) {
			throw new Error("The context limit must be 0 (the model's own limit) or a whole number of tokens");
		}
		this.store.settings = next;
		this.save();
		this.applySettings();
		return this.publicSettings();
	}

	private applySettings() {
		const s = this.settings;
		configureDns(s.dns, s.dnsUrl);
	}

	searchKeys() {
		const s = this.settings;
		return {
			brave: parseKeys(s.braveKey),
			tavily: parseKeys(s.tavilyKey),
			s1: parseKeys(s.s1Key),
			tinyfish: parseKeys(s.tinyfishKey),
			s1Search: s.s1Search ?? true,
			s1Crawl: s.s1Crawl ?? true,
			s1Screenshot: s.s1Screenshot ?? true,
			tinyfishSearch: s.tinyfishSearch ?? true,
			openaiSearch: s.openaiSearch ?? true,
			anthropicSearch: s.anthropicSearch ?? true,
			openaiSearchModel: s.openaiSearchModel ?? "gpt-5.6-luna",
			anthropicSearchModel: s.anthropicSearchModel ?? "claude-haiku-5.5",
			projectSearch: s.projectSearch ?? {},
			braveSearch: s.braveSearch ?? true,
			tavilySearch: s.tavilySearch ?? true,
		};
	}

	/** Adds the keys found in pasted text (one per line) to a service's keys; returns how many were new. */
	addSearchKeys(service: KeyService, text: string) {
		const field = KEY_FIELD[service];
		if (!field) throw new Error(`Unknown service: ${service}`);
		const have = parseKeys(this.settings[field]);
		const fresh = parseKeys(text).filter((k) => !have.includes(k));
		if (fresh.length) this.updateSettings({ [field]: [...have, ...fresh].join("\n") });
		return { added: fresh.length, settings: this.publicSettings() };
	}

	/** Removes a service's key by its position in the list publicSettings shows. */
	removeSearchKey(service: KeyService, index: number) {
		const field = KEY_FIELD[service];
		if (!field) throw new Error(`Unknown service: ${service}`);
		const keys = parseKeys(this.settings[field]);
		keys.splice(index, 1);
		return this.updateSettings({ [field]: keys.join("\n") });
	}

	private save() {
		writeSecureJson(this.file, this.store);
		this.exportEnv();
	}

	/** Tokens become env vars for everything the agent runs. */
	private exportEnv() {
		const gh = this.store.github?.token;
		for (const key of ["GITHUB_TOKEN", "GH_TOKEN"]) {
			if (gh) process.env[key] = gh;
			else delete process.env[key];
		}
		// Git's auth header, for this process and the shells it starts: git reads GIT_CONFIG_* as extra settings, so
		// `git clone`/`git push` on github.com sign in without a copy of the token in ~/.gitconfig (SECR-03). A
		// credential helper is no use here: it runs through git's compiled-in shell path, which Android git lacks.
		const headerKey = "http.https://github.com/.extraheader";
		if (gh) {
			process.env.GIT_CONFIG_COUNT = "1";
			process.env.GIT_CONFIG_KEY_0 = headerKey;
			process.env.GIT_CONFIG_VALUE_0 = `Authorization: Basic ${Buffer.from(`x-access-token:${gh}`).toString("base64")}`;
		} else {
			delete process.env.GIT_CONFIG_COUNT;
			delete process.env.GIT_CONFIG_KEY_0;
			delete process.env.GIT_CONFIG_VALUE_0;
		}
		if (this.store.vercel) process.env.VERCEL_TOKEN = this.store.vercel.token;
		else delete process.env.VERCEL_TOKEN;
		// What wrangler reads, so the agent can use it without logging in.
		const cf = this.store.cloudflare;
		if (cf) {
			process.env.CLOUDFLARE_API_TOKEN = cf.token;
			process.env.CLOUDFLARE_ACCOUNT_ID = cf.accountId;
		} else {
			delete process.env.CLOUDFLARE_API_TOKEN;
			delete process.env.CLOUDFLARE_ACCOUNT_ID;
		}
	}

	summary() {
		const { github, vercel, cloudflare, sshHosts } = this.store;
		const pub = join(this.home, ".ssh", "id_ed25519.pub");
		return {
			github: github ? { login: github.login, name: github.name, avatarUrl: github.avatarUrl, expired: !!github.expired } : null,
			vercel: vercel ? { username: vercel.username } : null,
			cloudflare: cloudflare ? { accounts: cloudflare.accounts, accountId: cloudflare.accountId } : null,
			ssh: {
				publicKey: existsSync(pub) ? readFileSync(pub, "utf8").trim() : null,
				// The fingerprint the app shows for a host, so the user can compare it with what the server prints.
				hosts: sshHosts.map((h) => ({ ...h, fingerprint: h.hostKey ? sshFingerprint(h.hostKey) : null })),
			},
		};
	}

	// -------------------------------------------------------------------------
	// GitHub

	/**
	 * Calls the GitHub REST API with the stored sign-in, refreshing it first when
	 * it is about to expire. A 401 refreshes once and retries; when that is not
	 * possible the account is marked expired and a GithubAuthError is thrown.
	 * An explicit [token] (signing in) is used as is.
	 */
	private async github(path: string, init: RequestInit = {}, token?: string): Promise<any> {
		if (token) return this.githubRequest(path, init, token);
		if (!this.store.github) throw new Error("Not signed in to GitHub");
		const fresh = await this.githubToken();
		try {
			return await this.githubRequest(path, init, fresh);
		} catch (e) {
			if ((e as any)?.status !== 401) throw e;
			// Rejected before its expiry (revoked, or the clock is off): one refresh, one retry.
			const again = await this.githubToken(true);
			try {
				return await this.githubRequest(path, init, again);
			} catch (e2) {
				if ((e2 as any)?.status === 401) this.markGithubExpired();
				throw (e2 as any)?.status === 401 ? new GithubAuthError() : e2;
			}
		}
	}

	private async githubRequest(path: string, init: RequestInit, token: string) {
		const res = await fetch(`https://api.github.com${path}`, {
			...init,
			signal: init.signal ?? AbortSignal.timeout(30_000),
			headers: {
				Accept: "application/vnd.github+json",
				Authorization: `Bearer ${token}`,
				"X-GitHub-Api-Version": "2022-11-28",
				...(init.body ? { "Content-Type": "application/json" } : {}),
				...init.headers,
			},
		});
		const body = res.status === 204 ? null : await res.json().catch(() => null);
		if (!res.ok) {
			const message = (body as any)?.message ?? res.statusText;
			const err = new Error(`GitHub: ${message} (${res.status})`) as Error & { status?: number };
			err.status = res.status;
			throw err;
		}
		return body as any;
	}

	/** GitHub REST call with the stored token, for other modules. */
	githubApi(path: string, init: RequestInit = {}) {
		return this.github(path, init);
	}

	async githubLogin(token: string, grant?: GithubGrant & { clientId?: string }) {
		token = token.trim();
		const user = await this.github("/user", {}, token);
		this.store.github = {
			token,
			login: user.login,
			name: user.name ?? null,
			email: user.email ?? `${user.id}+${user.login}@users.noreply.github.com`,
			avatarUrl: user.avatar_url,
			...this.grantFields(grant, grant?.clientId),
		};
		this.save();
		await this.configureGit();
		return this.summary();
	}

	/** Expiry and refresh fields from a token response; empty for tokens that do not expire. */
	private grantFields(grant: GithubGrant | undefined, clientId: string | undefined): Partial<GithubAccount> {
		const now = Date.now();
		const secs = (v: unknown) => (typeof v === "number" && v > 0 ? v : typeof v === "string" && Number(v) > 0 ? Number(v) : 0);
		const expiresIn = secs(grant?.expires_in);
		const refreshToken = typeof grant?.refresh_token === "string" && grant.refresh_token ? grant.refresh_token : undefined;
		return {
			refreshToken,
			expiresAt: expiresIn ? now + expiresIn * 1000 : undefined,
			refreshExpiresAt: secs(grant?.refresh_token_expires_in) ? now + secs(grant?.refresh_token_expires_in) * 1000 : undefined,
			clientId: refreshToken ? clientId : undefined,
			expired: false,
		};
	}

	private refreshing?: Promise<string>;

	/**
	 * The current access token, refreshed when it expires within the margin (or
	 * now, with [force]). Single-flight: GitHub rotates the refresh token on use,
	 * so two refreshes at once would sign the user out.
	 */
	async githubToken(force = false): Promise<string> {
		const gh = this.store.github;
		if (!gh) throw new Error("Not signed in to GitHub");
		if (gh.expired) throw new GithubAuthError();
		const due = gh.expiresAt !== undefined && Date.now() >= gh.expiresAt - GITHUB_REFRESH_MARGIN_MS;
		if (!force && !due) return gh.token;
		if (!gh.refreshToken || !gh.clientId) {
			// Nothing to refresh with: a token that has already expired is dead; otherwise try it.
			if (gh.expiresAt !== undefined && Date.now() >= gh.expiresAt) {
				this.markGithubExpired();
				throw new GithubAuthError();
			}
			if (force) {
				this.markGithubExpired();
				throw new GithubAuthError();
			}
			return gh.token;
		}
		this.refreshing ??= this.refreshGithub(gh).finally(() => {
			this.refreshing = undefined;
		});
		return this.refreshing;
	}

	private async refreshGithub(gh: GithubAccount): Promise<string> {
		if (gh.refreshExpiresAt !== undefined && Date.now() >= gh.refreshExpiresAt) {
			this.markGithubExpired();
			throw new GithubAuthError();
		}
		// Device-flow tokens refresh without a client secret (GitHub docs, "Refreshing user access tokens").
		// A network failure throws here without touching the account, so the next call tries again.
		const r = await this.githubOAuth("/login/oauth/access_token", {
			client_id: gh.clientId!,
			grant_type: "refresh_token",
			refresh_token: gh.refreshToken!,
		});
		if (typeof r.access_token !== "string" || !r.access_token) {
			// bad_refresh_token, unauthorized_client, ...: only a new sign-in helps.
			this.markGithubExpired();
			throw new GithubAuthError();
		}
		// Signed out or re-signed in meanwhile: leave the newer account alone. (Not githubToken():
		// this promise is still the in-flight refresh, so that would wait on itself.)
		if (this.store.github !== gh) {
			if (!this.store.github) throw new Error("Not signed in to GitHub");
			return this.store.github.token;
		}
		const fields = this.grantFields(r, gh.clientId);
		// GitHub rotates the refresh token on every use; should a response lack one, keep the old one.
		if (!fields.refreshToken) {
			delete fields.refreshToken;
			delete fields.refreshExpiresAt;
			delete fields.clientId;
		}
		Object.assign(gh, { token: r.access_token, ...fields });
		this.save();
		await this.configureGit();
		return gh.token;
	}

	/** Refreshes the token if it is due, for callers about to run git; never throws. */
	async githubFresh() {
		if (!this.store.github || this.store.github.expired) return;
		await this.githubToken().catch(() => {});
	}

	private markGithubExpired() {
		const gh = this.store.github;
		if (!gh || gh.expired) return;
		gh.expired = true;
		this.save();
		this.onChange?.();
	}

	/** Called when the account summary changes on its own (a sign-in expiring), so the app can redraw. */
	onChange?: () => void;

	/**
	 * The OAuth App Client ID for the device flow: the one entered in
	 * Settings wins, then the build-time env var. There is deliberately
	 * no built-in default: the upstream template's OAuth App ID must
	 * never be used, so an empty result means "not configured".
	 */
	private get githubClientId() {
		return (this.settings.githubClientId ?? "").trim() || GITHUB_CLIENT_ID;
	}

	/**
	 * GitHub device flow: the user types a short code at github.com/login/device
	 * instead of creating and pasting a token. Needs the Client ID of an OAuth
	 * App with "Enable Device Flow" ticked (the ID is public; there is no secret).
	 * Starting it also starts the host waiting for the approval (see [DeviceFlow]); one flow at a time.
	 */
	async githubDeviceStart() {
		if (!this.githubClientId) {
			throw new Error("Sign-in with a code needs a GitHub OAuth Client ID. Paste one under Advanced, or sign in with a token.");
		}
		const r = await this.githubOAuth("/login/device/code", { client_id: this.githubClientId, scope: "repo workflow read:org" });
		if (r.error || !r.device_code) {
			// "device_flow_disabled" means the OAuth App exists but the Device Flow box is not ticked.
			throw new Error((r.error_description as string) ?? (r.error as string) ?? "GitHub did not return a device code");
		}
		const expiresIn = (r.expires_in as number) ?? 900;
		const flow: DeviceFlow = {
			deviceCode: r.device_code as string,
			userCode: r.user_code as string,
			verificationUri: (r.verification_uri as string) ?? "https://github.com/login/device",
			expiresAt: Date.now() + expiresIn * 1000,
			interval: (r.interval as number) ?? 5,
			status: "pending",
			loginFailures: 0,
		};
		this.cancelDeviceFlow();
		this.deviceFlow = flow;
		this.waitForDeviceApproval(flow);
		return {
			deviceCode: flow.deviceCode,
			userCode: flow.userCode,
			verificationUri: flow.verificationUri,
			expiresIn,
			interval: flow.interval,
		};
	}

	private deviceFlow: DeviceFlow | null = null;

	private waitForDeviceApproval(flow: DeviceFlow) {
		flow.timer = setTimeout(() => void this.pollDeviceFlow(flow), flow.interval * 1000);
		flow.timer.unref();
	}

	private cancelDeviceFlow() {
		if (this.deviceFlow) clearTimeout(this.deviceFlow.timer);
		this.deviceFlow = null;
	}

	/** One round of the host's wait: ask GitHub, and sign in once the user has approved. */
	private async pollDeviceFlow(flow: DeviceFlow) {
		if (this.deviceFlow !== flow || flow.status !== "pending") return;
		if (Date.now() >= flow.expiresAt) {
			flow.status = "expired";
			return;
		}
		try {
			if (!flow.grant) {
				const r = await this.githubDeviceExchange(flow.deviceCode);
				if (this.deviceFlow !== flow) return;
				if (r.status === "grant") flow.grant = r.grant;
				else if (r.status === "slow_down") flow.interval = r.interval ?? flow.interval + 5;
				else if (r.status === "expired" || r.status === "denied") {
					flow.status = r.status;
					return;
				} else if (r.status === "error") {
					flow.status = "error";
					flow.error = r.error;
					return;
				}
			}
			if (flow.grant) {
				await this.githubLogin(flow.grant.access_token, { ...flow.grant, clientId: this.githubClientId });
				if (this.deviceFlow !== flow) return;
				flow.status = "done";
				// Nobody may be waiting for the answer any more: tell the app, so it shows the account by itself.
				this.onChange?.();
				return;
			}
		} catch (e) {
			// No network, or GitHub is down: keep asking until the code expires. Once GitHub has given the token, though,
			// a sign-in that keeps failing is a real problem, said rather than retried for ever.
			if (this.deviceFlow !== flow) return;
			if (flow.grant && ++flow.loginFailures >= DEVICE_LOGIN_ATTEMPTS) {
				flow.status = "error";
				flow.error = (e as Error).message;
				return;
			}
		}
		this.waitForDeviceApproval(flow);
	}

	/** Where the sign-in with a code stands, for an app that came back to it (or was away while it went on). */
	githubDeviceStatus() {
		const f = this.deviceFlow;
		if (!f) return { status: "none" as const };
		if (f.status === "pending" && Date.now() >= f.expiresAt) f.status = "expired";
		return {
			status: f.status,
			deviceCode: f.deviceCode,
			userCode: f.userCode,
			verificationUri: f.verificationUri,
			// Seconds left, not a time: the app's clock and a server's may differ.
			expiresIn: Math.max(0, Math.round((f.expiresAt - Date.now()) / 1000)),
			interval: f.interval,
			...(f.error ? { error: f.error } : {}),
		};
	}

	/** The user gave up on the sign-in: the host stops asking. */
	githubDeviceCancel() {
		this.cancelDeviceFlow();
		return { status: "none" as const };
	}

	/**
	 * What the app that polls for itself (an older one) gets: the host's own wait answers it, so GitHub is asked once
	 * per interval, not twice. A code the host has no flow for (it was restarted since) is asked about once, as before.
	 */
	async githubDevicePoll(deviceCode: string) {
		const flow = this.deviceFlow;
		if (flow?.deviceCode === deviceCode) {
			if (flow.status === "done") return { status: "done", state: this.summary() };
			if (flow.status === "error") throw new Error(flow.error ?? "GitHub login failed");
			return { status: flow.status === "pending" ? "pending" : flow.status };
		}
		const r = await this.githubDeviceExchange(deviceCode);
		if (r.status === "grant") return { status: "done", state: await this.githubLogin(r.grant.access_token, { ...r.grant, clientId: this.githubClientId }) };
		if (r.status === "error") throw new Error(r.error);
		return r;
	}

	/** One question to GitHub's token endpoint: has the user approved the code yet? */
	private async githubDeviceExchange(deviceCode: string): Promise<DeviceExchange> {
		const r = await this.githubOAuth("/login/oauth/access_token", {
			client_id: this.githubClientId,
			device_code: deviceCode,
			grant_type: "urn:ietf:params:oauth:grant-type:device_code",
		});
		if (typeof r.access_token === "string" && r.access_token) return { status: "grant", grant: r as Record<string, unknown> & { access_token: string } };
		switch (r.error) {
			case "authorization_pending":
				return { status: "pending" };
			case "slow_down":
				return { status: "slow_down", interval: r.interval as number | undefined };
			case "expired_token":
				return { status: "expired" };
			case "access_denied":
				return { status: "denied" };
			default:
				return { status: "error", error: (r.error_description as string) ?? (r.error as string) ?? "GitHub login failed" };
		}
	}

	private async githubOAuth(path: string, body: Record<string, string>) {
		const res = await fetch(`https://github.com${path}`, {
			method: "POST",
			signal: AbortSignal.timeout(30_000),
			headers: { Accept: "application/json", "Content-Type": "application/json", "User-Agent": "GripHub AI Agent" },
			body: JSON.stringify(body),
		});
		const text = await res.text();
		let json: Record<string, unknown>;
		try {
			json = JSON.parse(text);
		} catch {
			throw new Error(`GitHub answered ${res.status}: ${text.slice(0, 200)}`);
		}
		if (!res.ok && !json.error) throw new Error(`GitHub answered ${res.status}`);
		return json;
	}

	async githubLogout() {
		this.cancelDeviceFlow();
		delete this.store.github;
		this.save();
		await this.configureGit();
		return this.summary();
	}

	/**
	 * Commit identity in the global config, and no credential in it. The auth header used to be written there too
	 * (SECR-03), which left the base64 token in a plain file for as long as the sign-in lasted. It now rides in
	 * GIT_CONFIG_COUNT/_KEY_/_VALUE_ in the environment (see exportEnv), where the agent's shell inherits it and the
	 * encrypted store is the only copy on disk. The `--unset-all` clears a header an older version wrote.
	 */
	private async configureGit() {
		const gh = this.store.github;
		const key = "http.https://github.com/.extraheader";
		await run("git", ["config", "--global", "--unset-all", key], { cwd: this.home }).catch(() => {});
		if (!gh) return;
		await run("git", ["config", "--global", "user.name", gh.name ?? gh.login], { cwd: this.home });
		await run("git", ["config", "--global", "user.email", gh.email], { cwd: this.home });
		await run("git", ["config", "--global", "init.defaultBranch", "main"], { cwd: this.home });
	}

	async repos() {
		const clones = await this.workspaceClones();
		const list: any[] = [];
		for (let page = 1; page <= 5; page++) {
			const batch = await this.github(
				`/user/repos?per_page=100&page=${page}&sort=pushed&affiliation=owner,collaborator,organization_member`,
			);
			list.push(...batch);
			if (batch.length < 100) break;
		}
		return list.map((r) => ({
			fullName: r.full_name,
			name: r.name,
			owner: r.owner?.login,
			private: r.private,
			description: r.description ?? null,
			language: r.language ?? null,
			stars: r.stargazers_count ?? 0,
			pushedAt: r.pushed_at,
			defaultBranch: r.default_branch,
			...this.clonedAt(r.full_name, clones),
		}));
	}

	/**
	 * Workspace folders that are clones of a GitHub repository, keyed by
	 * lower-cased "owner/repo" (GitHub names are case-insensitive). Matched on
	 * the origin remote, never on the folder name: akun1/repo1 and akun2/repo1
	 * are different repositories that would both want the folder "repo1".
	 */
	private async workspaceClones(): Promise<Map<string, string>> {
		const out = new Map<string, string>();
		let names: string[] = [];
		try {
			names = readdirSync(this.workspace);
		} catch {
			return out;
		}
		await Promise.all(
			names.map(async (name) => {
				const dir = join(this.workspace, name);
				if (name.startsWith(".") || !existsSync(join(dir, ".git"))) return;
				// The URL as configured; `remote get-url` would apply url.insteadOf rewrites.
				const origin = (await gitRun(["config", "--get", "remote.origin.url"], { cwd: dir }).catch(() => "")).trim();
				const slug = parseGithubSlug(origin)?.toLowerCase();
				// Two folders with the same origin: the one named after the repo wins, as before.
				if (slug && (!out.has(slug) || name.toLowerCase() === slug.split("/")[1])) out.set(slug, dir);
			}),
		);
		return out;
	}

	private clonedAt(fullName: string, clones: Map<string, string>) {
		const path = clones.get(fullName.toLowerCase());
		return { cloned: path !== undefined, path: path ?? null };
	}

	/**
	 * The folder a new clone of [fullName] goes to: the repository's name, or
	 * "<name>-<owner>" (then "-2", "-3", ...) when that name is taken by any
	 * other file or folder.
	 */
	private cloneDest(fullName: string): string {
		const [owner, name] = fullName.split("/");
		const free = (n: string) => !existsSync(join(this.workspace, n));
		if (free(name)) return join(this.workspace, name);
		const base = `${name}-${owner}`;
		if (free(base)) return join(this.workspace, base);
		for (let i = 2; ; i++) if (free(`${base}-${i}`)) return join(this.workspace, `${base}-${i}`);
	}

	async clone(fullName: string, log: Log) {
		if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(fullName) || fullName.split("/").some((p) => p === "." || p === "..")) {
			throw new Error(`Not a GitHub repository name: ${fullName}`);
		}
		const existing = (await this.workspaceClones()).get(fullName.toLowerCase());
		if (existing) {
			log(`${fullName} is already cloned in ${basename(existing)}`);
			return { path: existing };
		}
		mkdirSync(this.workspace, { recursive: true });
		const dest = this.cloneDest(fullName);
		// From the workspace folder: a `.git` there (the agent can make one) would be read as the settings of this clone.
		await gitRun(["clone", "--progress", `https://github.com/${fullName}.git`, dest], {
			cwd: this.workspace,
			log,
		});
		return { path: dest };
	}

	// -------------------------------------------------------------------------
	// Projects in the workspace

	async projects() {
		const out = [];
		for (const name of readdirSync(this.workspace)) {
			const dir = join(this.workspace, name);
			if (name.startsWith(".") || !statSync(dir).isDirectory()) continue;
			const git = existsSync(join(dir, ".git"));
			let branch: string | null = null;
			let remote: string | null = null;
			let dirty = false;
			if (git) {
				branch = (await gitRun(["branch", "--show-current"], { cwd: dir }).catch(() => "")).trim() || null;
				remote = (await gitRun(["remote", "get-url", "origin"], { cwd: dir }).catch(() => "")).trim() || null;
				dirty = (await gitRun(["status", "--porcelain"], { cwd: dir }).catch(() => "")).trim().length > 0;
			}
			out.push({ name, path: dir, git, branch, remote, dirty, modified: statSync(dir).mtimeMs });
		}
		return out.sort((a, b) => b.modified - a.modified);
	}

	// -------------------------------------------------------------------------
	// SSH

	async sshKey() {
		const dir = join(this.home, ".ssh");
		const key = join(dir, "id_ed25519");
		mkdirSync(dir, { recursive: true, mode: 0o700 });
		chmodSync(dir, 0o700);
		if (!existsSync(key)) {
			// No passphrase: the agent's ssh runs with BatchMode (no terminal, nothing to type one into), and this is a
			// key of the app's own for deploys, not the user's personal key. App-private storage and 0600 are its
			// protection; the Keystore wraps the account tokens, not this file (see SECR-04 in the audit).
			await run("ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "griphub", "-f", key], { cwd: this.home });
		}
		chmodSync(key, 0o600);
		return readFileSync(`${key}.pub`, "utf8").trim();
	}

	/**
	 * Saves a host and pins its key. The key is read from the host first: without it the entry is not saved and the
	 * caller gets a plain error, because the alternative (`StrictHostKeyChecking accept-new`) would trust whatever
	 * answered first (NET-05).
	 */
	async saveSshHost(host: Partial<SshHost>, log?: Log) {
		const hostname = (host.host ?? "").trim();
		const user = (host.user ?? "").trim();
		if (!hostname || !user) throw new Error("Host and user are required");
		// These become lines in ~/.ssh/config: a newline or space would smuggle in directives of its own (a
		// ProxyCommand, say), so a plain hostname/IP and a plain user name are all that is accepted.
		if (/[\r\n\t\f\v ]/.test(hostname) || !/^[A-Za-z0-9][A-Za-z0-9.:_-]*$/.test(hostname)) {
			throw new Error(
				"The host must be a hostname or IP address: letters, digits, dots, colons, underscores and dashes, with no spaces or line breaks",
			);
		}
		if (!/^[a-z_][a-z0-9_-]{0,31}$/.test(user)) {
			throw new Error("The user must start with a lowercase letter or underscore and hold only a-z, 0-9, _ and -, up to 32 characters");
		}
		const rawPort = host.port as unknown;
		const port = rawPort === undefined || rawPort === null ? 22 : Number(rawPort);
		if (!Number.isInteger(port) || port < 1 || port > 65535) {
			throw new Error("The port must be a whole number from 1 to 65535");
		}
		const id = host.id ?? randomUUID();
		const previous = this.store.sshHosts.find((h) => h.id === id);
		// The key belongs to an address. Editing the name or the deploy folder keeps the pinned key; another
		// address or port is read afresh, never inherited from the old one.
		const hostKey =
			previous?.host === hostname && previous?.port === port && previous.hostKey
				? previous.hostKey
				: await this.scanHostKey(hostname, port, user);
		const entry: SshHost = {
			id,
			name: sanitizeAlias(host.name || hostname),
			host: hostname,
			port,
			user,
			path: host.path?.trim() || undefined,
			hostKey,
		};
		const i = this.store.sshHosts.findIndex((h) => h.id === entry.id);
		if (i >= 0) this.store.sshHosts[i] = entry;
		else this.store.sshHosts.push(entry);
		this.save();
		this.writeSshConfig();
		log?.(`Pinned the SSH host key of ${hostname}:${port}: ${sshFingerprint(hostKey)}`);
		return this.summary();
	}

	deleteSshHost(id: string) {
		this.store.sshHosts = this.store.sshHosts.filter((h) => h.id !== id);
		this.save();
		this.writeSshConfig();
		return this.summary();
	}

	/** A pinned known_hosts of the app's own, so the user's file (and a global one) cannot vouch for another key. */
	private get knownHostsFile() {
		return join(this.home, ".ssh", "griphub_known_hosts");
	}

	/** The known_hosts name of a host: ssh brackets an address that is not on port 22. */
	private static knownHostsName(h: SshHost) {
		return h.port === 22 ? h.host : `[${h.host}]:${h.port}`;
	}

	/**
	 * Reads the public host key of user@host:port. There is no out-of-band key for a host typed by hand, so the first
	 * read is trust-on-first-use: the fingerprint goes to the log and the summary for the user to compare, and after
	 * that a different key is refused (StrictHostKeyChecking yes), which is what accept-new in the config never did.
	 */
	private async scanHostKey(host: string, port: number, user: string): Promise<string> {
		const failed = `Could not read the SSH host key of ${host}:${port}, so the host was not saved. Check the address and the port, that sshd is running there, and try again.`;
		if (this.options.sshKeyscan) {
			const key = await this.options.sshKeyscan(host, port);
			if (!key || !SSH_KEY_LINE.test(key.trim())) throw new Error(failed);
			return key.trim();
		}
		const pick = (text: string): string | null => {
			// Only the key type and key are used: the name ssh writes may be hashed or bracketed.
			let best: string | null = null;
			for (const line of text.split(/\r?\n/)) {
				if (!line || line.startsWith("#")) continue;
				const parts = line.trim().split(/\s+/);
				if (parts.length < 3) continue;
				const candidate = `${parts[1]} ${parts[2]}`;
				if (!SSH_KEY_LINE.test(candidate)) continue;
				const rank = SSH_KEY_RANK.indexOf(parts[1]);
				if (rank < 0) continue;
				const bestRank = best ? SSH_KEY_RANK.indexOf(best.split(" ")[0]) : Number.MAX_SAFE_INTEGER;
				if (rank < bestRank) best = candidate;
			}
			return best;
		};
		// ssh-keyscan where the platform has it (a desktop); the Android bundle does not carry it.
		try {
			const out = await run("ssh-keyscan", ["-T", "10", "-p", String(port), "-t", "ed25519,ecdsa,rsa", host], {
				cwd: this.home,
				timeoutMs: 30_000,
			});
			const key = pick(out);
			if (key) return key;
		} catch {
			// Not there, or the host did not answer it: ssh itself is the fallback below.
		}
		// The app's ssh writes the key it meets into a scratch known_hosts, and the key is pinned below. A failed
		// sign-in is fine: the host key is written before auth. accept-new appears only in this scratch file, never
		// in the config that later runs with StrictHostKeyChecking yes.
		const scratch = mkdtempSync(join(tmpdir(), "griphub-hostkey-"));
		try {
			const file = join(scratch, "known_hosts");
			await run(
				"ssh",
				[
					"-T",
					"-p",
					String(port),
					"-o",
					"BatchMode=yes",
					"-o",
					"StrictHostKeyChecking=accept-new",
					"-o",
					`UserKnownHostsFile=${file}`,
					"-o",
					"GlobalKnownHostsFile=/dev/null",
					"-o",
					"PasswordAuthentication=no",
					"-o",
					"KbdInteractiveAuthentication=no",
					"-o",
					"ConnectTimeout=10",
					`${user}@${host}`,
					"true",
				],
				{ cwd: this.home, timeoutMs: 30_000 },
			).catch(() => "");
			const key = existsSync(file) ? pick(readFileSync(file, "utf8")) : null;
			if (key) return key;
		} finally {
			rmSync(scratch, { recursive: true, force: true });
		}
		throw new Error(failed);
	}

	/** Reads and pins the key of a host saved before keys were pinned (or one restored from an old backup). */
	private async ensureHostKey(h: SshHost, log?: Log): Promise<string> {
		if (h.hostKey) return h.hostKey;
		h.hostKey = await this.scanHostKey(h.host, h.port, h.user);
		this.save();
		this.writeSshConfig();
		this.onChange?.();
		log?.(`Pinned the SSH host key of ${h.host}:${h.port}: ${sshFingerprint(h.hostKey)}`);
		return h.hostKey;
	}

	/** Saved hosts become aliases in ~/.ssh/config so `ssh <name>` just works. */
	private writeSshConfig() {
		const file = join(this.home, ".ssh", "config");
		const begin = "# >>> griphub hosts (managed) >>>";
		const end = "# <<< griphub hosts <<<";
		let current = existsSync(file) ? readFileSync(file, "utf8") : "";
		const a = current.indexOf(begin);
		const b = current.indexOf(end);
		if (a >= 0 && b > a) current = current.slice(0, a) + current.slice(b + end.length);
		const key = join(this.home, ".ssh", "id_ed25519");
		const knownHosts = this.knownHostsFile;
		const blocks = this.store.sshHosts.map(
			(h) =>
				`Host ${h.name}\n  HostName ${h.host}\n  User ${h.user}\n  Port ${h.port}\n  IdentityFile ${key}\n  UserKnownHostsFile "${knownHosts}"\n  GlobalKnownHostsFile /dev/null\n  StrictHostKeyChecking yes\n`,
		);
		const managed = blocks.length ? `${begin}\n${blocks.join("\n")}${end}\n` : "";
		mkdirSync(join(this.home, ".ssh"), { recursive: true, mode: 0o700 });
		writeFileSync(file, `${managed}${current.trim() ? `\n${current.trim()}\n` : ""}`, { mode: 0o600 });
		this.writeKnownHosts();
	}

	/** The pinned keys, one line each, from this app's hosts alone. */
	private writeKnownHosts() {
		const lines = this.store.sshHosts
			.filter((h) => h.hostKey)
			.map((h) => `${Integrations.knownHostsName(h)} ${h.hostKey}`);
		mkdirSync(join(this.home, ".ssh"), { recursive: true, mode: 0o700 });
		writeFileSync(this.knownHostsFile, lines.length ? `${lines.join("\n")}\n` : "", { mode: 0o600 });
	}

	async sshTest(id: string, log: Log) {
		const h = this.host(id);
		await this.ensureHostKey(h, log);
		await run("ssh", ["-F", join(this.home, ".ssh", "config"), "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", h.name, "echo connected: $(uname -sn)"], {
			cwd: this.home,
			log,
		});
		return { ok: true };
	}

	private host(id: string) {
		const h = this.store.sshHosts.find((x) => x.id === id);
		if (!h) throw new Error("Unknown SSH host");
		return h;
	}

	// -------------------------------------------------------------------------
	// Vercel

	private async vercel(path: string, init: RequestInit = {}, token = this.store.vercel?.token) {
		if (!token) throw new Error("Not connected to Vercel");
		const res = await fetch(`https://api.vercel.com${path}`, {
			...init,
			signal: init.signal ?? AbortSignal.timeout(30_000),
			headers: { Authorization: `Bearer ${token}`, ...init.headers },
		});
		const body = await res.json().catch(() => null);
		if (!res.ok) throw new Error(`Vercel: ${(body as any)?.error?.message ?? res.statusText} (${res.status})`);
		return body as any;
	}

	async vercelLogin(token: string) {
		token = token.trim();
		const { user } = await this.vercel("/v2/user", {}, token);
		this.store.vercel = { token, username: user.username ?? user.email };
		this.save();
		return this.summary();
	}

	vercelLogout() {
		delete this.store.vercel;
		this.save();
		return this.summary();
	}

	// -------------------------------------------------------------------------
	// Cloudflare (cloudflare.ts)

	async cloudflareLogin(token: string) {
		token = token.trim();
		const accounts = await Cloudflare.accounts(token);
		this.store.cloudflare = { token, accounts, accountId: accounts[0].id };
		this.save();
		return this.summary();
	}

	cloudflareSelectAccount(accountId: string) {
		const cf = this.store.cloudflare;
		if (!cf) throw new Error("Not connected to Cloudflare");
		if (!cf.accounts.some((a) => a.id === accountId)) throw new Error("Unknown Cloudflare account");
		cf.accountId = accountId;
		this.save();
		return this.summary();
	}

	cloudflareLogout() {
		delete this.store.cloudflare;
		this.save();
		return this.summary();
	}

	private cloudflare() {
		const cf = this.store.cloudflare;
		if (!cf) throw new Error("Not connected to Cloudflare");
		return new Cloudflare(cf.token, cf.accountId);
	}

	/** Commands in the Linux container (wrangler and npm live there), when it is installed. */
	private containerRunner() {
		if (this.options.server) return this.serverRunner();
		const rootfs = process.env.GRIPHUB_ROOTFS;
		const available = !!rootfs && existsSync(join(rootfs, "etc"));
		return {
			available,
			run: async (cmd: string, args: string[], opts: { cwd: string; log?: Log }) => {
				try {
					return await run(cmd, args, opts);
				} catch (e) {
					// bash says "npm: command not found", busybox sh "npm: not found".
					if (/\b(npx|npm): (command )?not found/.test((e as Error).message)) {
						const alpine = !!rootfs && existsSync(join(rootfs, "etc", "alpine-release"));
						const install = alpine ? "apk add nodejs npm" : "apt-get install -y nodejs npm";
						throw new Error(`Node.js isn't installed in the Linux container. Ask the agent to install it (${install}), then deploy again.`);
					}
					throw e;
				}
			},
		};
	}

	/**
	 * On a server, `box -c` is the rootless container when it is set up (the same launcher the agent's shell uses), and
	 * a plain shell on the server otherwise: Node.js is installed there for the host, so wrangler and npm can run.
	 */
	private serverRunner() {
		const box = this.options.boxScript?.() ?? null;
		return {
			available: true,
			run: async (cmd: string, args: string[], opts: { cwd: string; log?: Log }) => {
				try {
					return await run(cmd === "box" ? (box ?? "/bin/sh") : cmd, args, opts);
				} catch (e) {
					if (box && /\b(npx|npm): (command )?not found/.test((e as Error).message)) {
						throw new Error("Node.js isn't installed in the box. Ask the agent to install it (apt-get install -y nodejs npm), then deploy again.");
					}
					throw e;
				}
			},
		};
	}

	/** `npm run build` (installing dependencies first if needed) in the container, before a deploy. */
	private async build(root: string, log: Log) {
		const container = this.containerRunner();
		if (!container.available) {
			throw new Error("Building needs the Linux container with Node.js (Settings > Linux container). Or build the project first and deploy its output folder.");
		}
		if (!existsSync(join(root, "package.json"))) throw new Error("No package.json to build");
		log("Building (npm run build)…");
		const install = existsSync(join(root, "node_modules")) ? "" : "npm install && ";
		try {
			await container.run("box", ["-c", `${install}npm run build`], { cwd: root, log });
		} catch (e) {
			const message = (e as Error).message;
			if (message.startsWith("Node.js isn't installed")) throw e;
			// The log above has npm's own output; say what failed in words.
			if (/Missing script: "?build/.test(message)) {
				throw new Error("package.json has no build script. Choose a folder that is already built, or add a build script.");
			}
			throw new Error(`The build failed (npm ${install ? "install or " : ""}run build); see the log above.\n${message}`);
		}
	}

	// -------------------------------------------------------------------------
	// Deploy

	async deploy(target: string, dir: string, options: Record<string, any>, log: Log) {
		// A Cloudflare deploy may build its output folder first.
		if (!existsSync(dir) && !(target.startsWith("cloudflare") && options.build)) {
			// Name it the way the user typed it: relative to the project, not the app's private path.
			const root = typeof options.root === "string" ? options.root : null;
			const shown = root ? relative(root, dir) || "." : basename(dir);
			throw new Error(`No such folder: ${shown}${target.startsWith("cloudflare") ? ". Build the project first, or turn on Build first." : ""}`);
		}
		// Pages and Vercel deploys publish to the public internet: the UI must
		// have shown the resolved target and the user must have confirmed it.
		if ((target === "github_pages" || target === "vercel") && options.confirmed !== true) {
			throw new Error("Confirm the deploy target before deploying.");
		}
		switch (target) {
			case "vercel":
				return this.deployVercel(dir, options, log);
			case "github_pages":
				return this.deployPages(dir, options, log);
			case "cloudflare_workers":
			case "cloudflare_pages": {
				const root = typeof options.root === "string" && existsSync(options.root) ? options.root : dir;
				const rel = relative(root, dir);
				if (rel.startsWith("..")) throw new Error("The folder to deploy must be inside the project");
				if (options.build) {
					await this.build(root, log);
					if (!existsSync(dir)) throw new Error(`The build didn't produce ${relative(root, dir) || dir}`);
				}
				const cf = this.cloudflare();
				return target === "cloudflare_workers"
					? cf.deployWorker(dir, root, { name: options.name, spa: !!options.spa }, log, this.containerRunner())
					: cf.deployPages(dir, root, { project: options.name, preview: !!options.preview }, log, this.containerRunner());
			}
			case "ssh":
				return this.deploySsh(dir, options, log);
			default:
				throw new Error(`Unknown deploy target: ${target}`);
		}
	}

	private async deployVercel(dir: string, options: Record<string, any>, log: Log) {
		const files = walk(dir);
		if (files.length === 0) throw new Error("Nothing to deploy: the folder is empty");
		log(`Uploading ${files.length} files…`);
		const manifest = [];
		let done = 0;
		for (const rel of files) {
			const data = readFileSync(join(dir, rel));
			const sha = createHash("sha1").update(data).digest("hex");
			await this.vercel("/v2/files", {
				method: "POST",
				headers: { "Content-Type": "application/octet-stream", "x-vercel-digest": sha },
				body: data,
			});
			manifest.push({ file: rel.split("\\").join("/"), sha, size: data.length });
			done++;
			if (done % 10 === 0 || done === files.length) log(`  ${done}/${files.length}`);
		}
		const name = sanitizeProject(options.project || basename(dir));
		log(`Creating deployment for ${name}…`);
		let dep = await this.vercel("/v13/deployments?skipAutoDetectionConfirmation=1", {
			method: "POST",
			headers: { "Content-Type": "application/json" },
			body: JSON.stringify({ name, files: manifest, target: options.preview ? undefined : "production" }),
		});
		const inspector: string | null = dep.inspectorUrl ?? null;
		const report = (state: string) => {
			const done = ["READY", "ERROR", "CANCELED"].includes(state);
			log.ci?.({
				provider: "vercel",
				runs: [
					{
						id: dep.id,
						name: `Vercel · ${name}`,
						status: done ? "completed" : state === "QUEUED" || state === "INITIALIZING" ? "queued" : "in_progress",
						conclusion: done ? (state === "READY" ? "success" : "failure") : null,
						url: inspector,
						jobs: [],
					},
				],
			});
		};
		report(dep.readyState);
		const events = new AbortController();
		void this.streamVercelBuild(dep.id, log, events.signal);
		const started = Date.now();
		try {
			while (!["READY", "ERROR", "CANCELED"].includes(dep.readyState) && Date.now() - started < 15 * 60_000) {
				await sleep(3000);
				dep = await this.vercel(`/v13/deployments/${dep.id}`);
				report(dep.readyState);
			}
		} finally {
			// Let the last build lines land before closing the stream.
			await sleep(1000);
			events.abort();
		}
		if (dep.readyState !== "READY") throw new Error(`Deployment ${dep.readyState?.toLowerCase() ?? "timed out"}`);
		const url = `https://${dep.alias?.[0] ?? dep.url}`;
		log(`Live at ${url}`);
		return { url };
	}

	/** Follows a deployment's build output (the same log the Vercel dashboard shows). */
	private async streamVercelBuild(id: string, log: Log, signal: AbortSignal) {
		try {
			const res = await fetch(`https://api.vercel.com/v3/deployments/${id}/events?follow=1&builds=1`, {
				headers: { Authorization: `Bearer ${this.store.vercel?.token}` },
				signal,
			});
			if (!res.ok || !res.body) return;
			const decoder = new TextDecoder();
			let buffer = "";
			for await (const chunk of res.body as any as AsyncIterable<Uint8Array>) {
				buffer += decoder.decode(chunk, { stream: true });
				let nl: number;
				while ((nl = buffer.indexOf("\n")) >= 0) {
					const line = buffer.slice(0, nl).trim();
					buffer = buffer.slice(nl + 1);
					if (!line) continue;
					try {
						const ev = JSON.parse(line);
						const text = ev.payload?.text ?? ev.text;
						if (typeof text === "string" && text.trim()) log(`│ ${text.trimEnd()}`);
					} catch {
						// Keep-alive or partial line.
					}
				}
			}
		} catch {
			// Aborted when the deployment settles, or the stream is unavailable; state polling still reports.
		}
	}

	/**
	 * Waits for every GitHub Actions run on `sha` (Pages' own build plus any
	 * workflows the repo has), reporting jobs and steps as they progress.
	 * Throws with the failing job's log tail if one fails.
	 */
	async watchActions(slug: string, sha: string, log: Log) {
		const deadline = Date.now() + 20 * 60_000;
		const appearBy = Date.now() + 90_000;
		const announced = new Map<string, string>();
		while (Date.now() < deadline) {
			const { workflow_runs: list = [] } = await this.github(
				`/repos/${slug}/actions/runs?head_sha=${sha}&per_page=20`,
			).catch(() => ({ workflow_runs: [] }));
			if (list.length === 0) {
				if (Date.now() > appearBy) {
					log("No CI runs were started for this commit");
					return;
				}
				await sleep(4000);
				continue;
			}
			const runs: CiRun[] = [];
			for (const r of list) {
				const { jobs = [] } = await this.github(`/repos/${slug}/actions/runs/${r.id}/jobs`).catch(() => ({ jobs: [] }));
				runs.push({
					id: String(r.id),
					name: r.name ?? r.display_title ?? "workflow",
					status: r.status,
					conclusion: r.conclusion ?? null,
					url: r.html_url ?? null,
					jobs: jobs.map((j: any) => ({
						id: j.id,
						name: j.name,
						status: j.status,
						conclusion: j.conclusion ?? null,
						steps: (j.steps ?? []).map((s: any) => ({ name: s.name, status: s.status, conclusion: s.conclusion ?? null })),
					})),
				});
				for (const j of jobs) {
					const state = j.conclusion ?? j.status;
					const key = `${r.id}/${j.id}`;
					if (announced.get(key) !== state) {
						announced.set(key, state);
						log(`${r.name} › ${j.name}: ${state.replace(/_/g, " ")}`);
					}
				}
			}
			log.ci?.({ provider: "github", runs });
			if (runs.every((r) => r.status === "completed")) {
				const failed = list.filter((r: any) => FAILED.has(r.conclusion));
				for (const r of failed) {
					const run = runs.find((x) => x.id === String(r.id))!;
					for (const j of run.jobs as any[]) {
						if (!FAILED.has(j.conclusion)) continue;
						const tail = await this.jobLogTail(slug, j.id);
						log(`── ${r.name} › ${j.name} failed ──`);
						for (const line of tail) log(line);
					}
				}
				if (failed.length) throw new Error(`CI failed: ${failed.map((r: any) => r.name).join(", ")}`);
				return;
			}
			await sleep(4000);
		}
		log("Stopped waiting for CI after 20 minutes");
	}

	/** CI for the latest commit of a project folder with a GitHub remote. */
	async watchProject(dir: string, log: Log) {
		const remote = (await gitRun(["remote", "get-url", "origin"], { cwd: dir }).catch(() => "")).trim();
		const slug = parseGithubSlug(remote);
		if (!slug) throw new Error("This folder has no GitHub remote");
		const sha = (await gitRun(["rev-parse", "HEAD"], { cwd: dir })).trim();
		log(`CI for ${slug}@${sha.slice(0, 7)}`);
		await this.watchActions(slug, sha, log);
		return { url: null };
	}

	private async jobLogTail(slug: string, jobId: number, lines = 30) {
		try {
			const res = await fetch(`https://api.github.com/repos/${slug}/actions/jobs/${jobId}/logs`, {
				signal: AbortSignal.timeout(60_000),
				headers: { Authorization: `Bearer ${await this.githubToken()}`, Accept: "application/vnd.github+json" },
			});
			if (!res.ok) return [`(logs unavailable: ${res.status})`];
			const text = await res.text();
			// Drop the timestamp prefix GitHub puts on every line.
			return text
				.split("\n")
				.map((l) => l.replace(/^\d{4}-\d\d-\d\dT[\d:.]+Z\s?/, "").trimEnd())
				.filter(Boolean)
				.slice(-lines);
		} catch {
			return ["(logs unavailable)"];
		}
	}

	/**
	 * Resolves a deploy target without side effects, so the UI can confirm
	 * the exact destination (repository + visibility) before anything is
	 * pushed. Only read-only calls happen here.
	 */
	async deployPlan(target: string, dir: string, options: Record<string, any>) {
		if (target === "github_pages") {
			const gh = this.store.github;
			if (!gh) throw new Error("Sign in to GitHub first");
			const origin = (await gitRun(["remote", "get-url", "origin"], { cwd: dir }).catch(() => "")).trim();
			const slug = parseGithubSlug(origin);
			if (slug) {
				const repo = await this.github(`/repos/${slug}`).catch(() => null);
				return {
					target,
					dir,
					repo: slug,
					willCreate: false,
					visibility: repo == null ? "unknown" : repo.private === true ? "private" : "public",
					branch: "gh-pages",
				};
			}
			const name = sanitizeRepo(options.repo || basename(dir));
			return {
				target,
				dir,
				repo: `${gh.login}/${name}`,
				willCreate: true,
				visibility: "public",
				branch: "gh-pages",
				note: "New repositories are created public so Pages serves on free accounts.",
			};
		}
		if (target === "vercel") {
			return {
				target,
				dir,
				project: sanitizeProject(options.project || basename(dir)),
				preview: options.preview === true,
			};
		}
		if (target === "ssh") {
			const h = this.host(options.hostId);
			const remoteDir = (options.remotePath || h.path || "").trim();
			const files = walk(dir);
			return {
				target,
				dir,
				server: `${h.user}@${h.host}`,
				remoteDir,
				files: files.length,
				// What stays home, so the dialog can name it (.env above all).
				skipped: skippedEntries(dir),
			};
		}
		return { target, dir };
	}

	/**
	 * GitHub Pages deploy that never touches the user's own repository: only
	 * the selected folder's filtered content is copied to a temp dir and
	 * pushed to a dedicated gh-pages branch. The old code ran `git add -A`
	 * in the project (staging the whole tree, .env included), committed to
	 * the current branch, deleted a non-GitHub origin, and created public
	 * repos silently; Pages then served the branch root (or /docs), not the
	 * selected folder.
	 */
	private async deployPages(dir: string, options: Record<string, any>, log: Log) {
		const gh = this.store.github;
		if (!gh) throw new Error("Sign in to GitHub first");
		if (options.confirmed !== true) throw new Error("Confirm the deploy target (repository + visibility) before deploying.");
		// Resolve the target repo read-only: the user's local repo is never modified.
		const origin = (await gitRun(["remote", "get-url", "origin"], { cwd: dir }).catch(() => "")).trim();
		let slug = parseGithubSlug(origin);
		if (!slug) {
			const name = sanitizeRepo(options.repo || basename(dir));
			log(`Creating GitHub repository ${gh.login}/${name}…`);
			const repo = await this.github("/user/repos", {
				method: "POST",
				body: JSON.stringify({ name, private: false, description: "Deployed from GripHub AI Agent" }),
			}).catch(async (e) => {
				if ((e as any).status === 422) return this.github(`/repos/${gh.login}/${name}`);
				throw e;
			});
			slug = repo.full_name as string;
		}
		if (options.planRepo && options.planRepo !== slug) {
			throw new Error("Deploy target changed since confirmation; confirm again.");
		}
		const branch = "gh-pages";
		const files = walk(dir);
		if (files.length === 0) throw new Error("Nothing to deploy: the folder is empty");
		log(`Deploying ${files.length} files from ${basename(dir)} to ${slug} (${branch})…`);
		const tmp = mkdtempSync(join(tmpdir(), "griphub-deploy-"));
		try {
			for (const rel of files) {
				const target = join(tmp, rel);
				mkdirSync(dirname(target), { recursive: true });
				copyFileSync(join(dir, rel), target);
			}
			const git = (args: string[]) => run("git", args, { cwd: tmp, log });
			const quiet = (args: string[]) => run("git", args, { cwd: tmp });
			await git(["init", "-b", branch]);
			await git(["add", "-A"]);
			await git(["commit", "-m", options.message || "Deploy from GripHub AI Agent"]);
			await quiet(["remote", "add", "origin", `https://github.com/${slug}.git`]);
			// Push with a lease when the branch already exists, so a
			// concurrent change to the deploy branch is refused, not clobbered.
			const lease = (await quiet(["fetch", "origin", branch]).then(() => quiet(["rev-parse", "FETCH_HEAD"])).catch(() => "")).trim();
			await git(lease ? ["push", `--force-with-lease=${branch}:${lease}`, "origin", `HEAD:${branch}`] : ["push", "origin", `HEAD:${branch}`]);
			log("Enabling GitHub Pages…");
			try {
				await this.github(`/repos/${slug}/pages`, {
					method: "POST",
					body: JSON.stringify({ source: { branch, path: "/" } }),
				});
			} catch (e) {
				if ((e as any).status !== 409) throw e;
				await this.github(`/repos/${slug}/pages`, {
					method: "PUT",
					body: JSON.stringify({ source: { branch, path: "/" } }),
				}).catch(() => {});
			}
			const pages = await this.github(`/repos/${slug}/pages`);
			const url = pages.html_url as string;
			const sha = (await quiet(["rev-parse", "HEAD"])).trim();
			log(`Waiting for CI on ${sha.slice(0, 7)}…`);
			await this.watchActions(slug, sha, log);
			log(`Live at ${url}`);
			return { url, repo: `https://github.com/${slug}` };
		} finally {
			rmSync(tmp, { recursive: true, force: true });
		}
	}

	/**
	 * SSH deploy of exactly the files every other target uploads (see walk):
	 * no dotfiles (.env), no .git or node_modules, no symlinks. It used to
	 * rsync/scp the whole folder minus .git and node_modules, so a project's
	 * .env landed on the server, often inside the web root.
	 */
	private async deploySsh(dir: string, options: Record<string, any>, log: Log) {
		if (options.confirmed !== true) throw new Error("Confirm the deploy target (server + folder) before deploying.");
		const h = this.host(options.hostId);
		await this.ensureHostKey(h, log);
		const remoteDir = (options.remotePath || h.path || "").trim();
		if (!remoteDir) throw new Error("Choose a remote folder to deploy into");
		const files = walk(dir);
		if (!files.length) throw new Error("Nothing to deploy: the folder has no files (dotfiles are never uploaded)");
		const config = join(this.home, ".ssh", "config");
		const target = `${h.name}:${remoteDir.replace(/\/?$/, "/")}`;
		log(`Syncing ${files.length} files to ${h.user}@${h.host}:${remoteDir}…`);
		await run("ssh", ["-F", config, "-o", "BatchMode=yes", h.name, `mkdir -p '${remoteDir.replace(/'/g, "'\\''")}'`], {
			cwd: dir,
			log,
		});
		const tmp = mkdtempSync(join(tmpdir(), "griphub-ssh-"));
		try {
			const list = join(tmp, "files.txt");
			writeFileSync(list, `${files.join("\n")}\n`);
			try {
				await run("rsync", ["-az", "--stats", `--files-from=${list}`, "-e", `ssh -F ${config} -o BatchMode=yes`, `${dir}/`, target], {
					cwd: dir,
					log,
				});
			} catch (e) {
				if (!/rsync.*(not found|No such file)|protocol/i.test(String((e as Error).message))) throw e;
				log("rsync unavailable on the server, falling back to scp");
				// scp copies trees, not lists: stage the filtered files first.
				const stage = join(tmp, "stage");
				for (const f of files) {
					mkdirSync(dirname(join(stage, f)), { recursive: true });
					copyFileSync(join(dir, f), join(stage, f));
				}
				await run("scp", ["-F", config, "-S", "ssh", "-o", "BatchMode=yes", "-r", `${stage}/.`, target], { cwd: dir, log });
			}
		} finally {
			rmSync(tmp, { recursive: true, force: true });
		}
		log("Done");
		return { url: null };
	}
}

// ---------------------------------------------------------------------------
// Helpers

/** A public host key line: the type and the base64 key, nothing else. */
const SSH_KEY_LINE = /^(ssh-ed25519|ecdsa-sha2-nistp(?:256|384|521)|ssh-rsa) [A-Za-z0-9+/]+={0,2}$/;

/** Which host key to keep when a host offers several; ed25519 first, rsa last. */
const SSH_KEY_RANK = ["ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa"];

/** What `ssh-keygen -lf` prints for a key: SHA256 over the key blob, base64 without padding. */
export function sshFingerprint(keyLine: string): string {
	const blob = (keyLine.trim().split(/\s+/)[1] ?? "").replace(/=+$/, "");
	return `SHA256:${createHash("sha256").update(Buffer.from(blob, "base64")).digest("base64").replace(/=+$/, "")}`;
}

/** Runs a command, streaming lines to `log`. Resolves with stdout. */
/**
 * Runs a child process and returns its stdout. A hung git/ssh/rsync used to
 * block forever (no timeout anywhere); every call now dies after
 * `timeoutMs` (default 10 minutes) with a clear error instead.
 */
export function run(cmd: string, args: string[], opts: { cwd: string; log?: Log; timeoutMs?: number; env?: NodeJS.ProcessEnv }): Promise<string> {
	return new Promise((resolve, reject) => {
		const child = spawn(cmd, args, { cwd: opts.cwd, env: opts.env ?? process.env });
		let stdout = "";
		const tail: string[] = [];
		let done = false;
		const timer = setTimeout(() => {
			if (done) return;
			done = true;
			child.kill("SIGKILL");
			reject(new Error(`${cmd} timed out after ${opts.timeoutMs ?? 600_000}ms`));
		}, opts.timeoutMs ?? 600_000);
		timer.unref?.();
		const finish = (fn: () => void) => {
			if (done) return;
			done = true;
			clearTimeout(timer);
			fn();
		};
		const feed = (chunk: Buffer, keep: boolean) => {
			const text = chunk.toString("utf8");
			if (keep) stdout += text;
			// git progress redraws with \r; treat each redraw as a line.
			for (const line of text.split(/\r?\n|\r/)) {
				if (!line.trim()) continue;
				tail.push(line);
				if (tail.length > 20) tail.shift();
				opts.log?.(line);
			}
		};
		child.stdout.on("data", (c) => feed(c, true));
		child.stderr.on("data", (c) => feed(c, false));
		child.on("error", (e) => finish(() => reject(e)));
		child.on("close", (code) => {
			finish(() => {
				if (code === 0) resolve(stdout);
				else reject(new Error(`${cmd} exited with ${code}\n${tail.slice(-6).join("\n")}`));
			});
		});
	});
}

/**
 * git in a project folder, which the agent can write the git settings of: see gitsafe.ts for what that means and what is
 * done about it. Everything that runs git in a folder the agent worked in goes through here (or gitops.ts), not `run`.
 */
export async function gitRun(args: string[], opts: { cwd: string; log?: Log; timeoutMs?: number }): Promise<string> {
	await assertRepoConfigSafe(opts.cwd);
	return run("git", [...SAFE_GIT_FLAGS, ...args], { ...opts, env: gitEnv() });
}

const SKIP_DIRS = new Set([".git", "node_modules", ".vercel", ".next", ".DS_Store"]);

/**
 * Files under a folder, for deploys. Dotfiles (.env included) and symlinks
 * are never uploaded: a symlink could point outside the folder (or at
 * /etc), and dotfiles are where secrets live. statSync follows symlinks,
 * so lstatSync is what makes the symlink check real.
 */
/** Top-level names a deploy leaves out (dotfiles and SKIP_DIRS), for the confirm dialog. */
export function skippedEntries(root: string): string[] {
	return readdirSync(root)
		.filter((name) => SKIP_DIRS.has(name) || name.startsWith("."))
		.sort();
}

export function walk(root: string, dir = root, out: string[] = []): string[] {
	for (const name of readdirSync(dir)) {
		if (SKIP_DIRS.has(name) || name.startsWith(".")) continue;
		const path = join(dir, name);
		const st = lstatSync(path);
		if (st.isSymbolicLink()) continue;
		if (st.isDirectory()) walk(root, path, out);
		else if (st.isFile()) out.push(relative(root, path));
		if (out.length > 5000) throw new Error("Too many files to deploy (over 5000)");
	}
	return out;
}

function parseGithubSlug(url: string): string | null {
	const m = url.match(/github\.com[:/]([^/]+\/[^/]+?)(?:\.git)?\/?$/);
	return m ? m[1] : null;
}

function sanitizeAlias(s: string) {
	return s.trim().replace(/[^A-Za-z0-9._-]+/g, "-") || "server";
}

function sanitizeRepo(s: string) {
	return s.trim().replace(/[^A-Za-z0-9._-]+/g, "-").replace(/^-+|-+$/g, "") || "site";
}

function sanitizeProject(s: string) {
	return (
		s
			.toLowerCase()
			.replace(/[^a-z0-9-]+/g, "-")
			.replace(/^-+|-+$/g, "")
			.slice(0, 90) || "site"
	);
}
