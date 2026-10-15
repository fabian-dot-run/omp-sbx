/**
 * Registers the host's oMLX server as an omp provider named `omlx`.
 *
 * This file ships via the omlx-mixin kit, which drops it into the workload's
 * shared extensions directory; omp-init.sh loads every .ts file found there
 * with --extension, so attaching the mixin is the opt-in. The port comes from
 * OMP_SBX_OMLX_PORT (the mixin's `port` arg); the key, if any, from
 * OMLX_API_KEY (the mixin's proxy-managed credential).
 *
 * Why an extension and not a models.yml entry: ~/.omp is the host's config
 * dir, mounted into every sandbox. A models.yml provider pointing at
 * host.docker.internal would land in the host config too, where that name
 * resolves to nothing. Registering at runtime keeps the sandbox-only URL in the
 * sandbox.
 *
 * Models are discovered rather than listed: oMLX serves whatever sits in its
 * model directory, and that changes more often than this file should.
 */

const PROVIDER = "omlx";
const DEFAULT_CONTEXT_WINDOW = 32_768;
const DEFAULT_MAX_TOKENS = 8_192;
// oMLX lists embedding, reranker, audio and its MarkItDown converter alongside
// the chat models. Only these two can hold a conversation.
const CHAT_TYPES = new Set(["llm", "vlm"]);

interface ModelConfig {
	id: string;
	name: string;
	reasoning: boolean;
	input: ("text" | "image")[];
	cost: { input: number; output: number; cacheRead: number; cacheWrite: number };
	contextWindow: number;
	maxTokens: number;
}
interface Pi {
	registerProvider(
		name: string,
		config: {
			baseUrl: string;
			apiKey: string;
			api: "openai-completions";
			authHeader: boolean;
			fetchDynamicModels: (apiKey: string | undefined) => Promise<readonly ModelConfig[]>;
		},
	): void;
}

/** One entry of oMLX's /v1/models/status, the listing that carries model types. */
interface StatusEntry {
	id: string;
	model_alias?: string;
	model_type?: string;
	is_hidden?: boolean;
	max_context_window?: number | null;
	model_context_length?: number | null;
	max_tokens?: number | null;
}
/** One entry of the plain OpenAI-style /v1/models. */
interface ListEntry {
	id: string;
	max_model_len?: number | null;
}

function positive(...values: (number | null | undefined)[]): number | undefined {
	return values.find((v): v is number => typeof v === "number" && v > 0);
}

function toModel(id: string, contextWindow: number | undefined, maxTokens: number | undefined, vision: boolean): ModelConfig {
	const window = contextWindow ?? DEFAULT_CONTEXT_WINDOW;
	return {
		id,
		name: `${id} (oMLX)`,
		reasoning: false,
		input: vision ? ["text", "image"] : ["text"],
		cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
		contextWindow: window,
		// oMLX's own default output cap can exceed a small model's window.
		maxTokens: Math.min(maxTokens ?? DEFAULT_MAX_TOKENS, window),
	};
}

async function getJson<T>(url: string, apiKey: string | undefined): Promise<T> {
	const response = await fetch(url, {
		headers: apiKey ? { Authorization: `Bearer ${apiKey}` } : {},
		signal: AbortSignal.timeout(10_000),
	});
	if (!response.ok) throw new Error(`${url}: HTTP ${response.status}`);
	return (await response.json()) as T;
}

/**
 * Prefers /v1/models/status, which says which models are chat models and which
 * take images. Falls back to /v1/models for an oMLX old enough to lack it,
 * where every entry is taken as a text model.
 */
async function discover(baseUrl: string, apiKey: string | undefined): Promise<ModelConfig[]> {
	try {
		const status = await getJson<{ models?: StatusEntry[] }>(`${baseUrl}/models/status`, apiKey);
		if (Array.isArray(status.models)) {
			return status.models
				.filter(m => !m.is_hidden && CHAT_TYPES.has(m.model_type ?? ""))
				.map(m =>
					toModel(
						m.model_alias || m.id,
						positive(m.max_context_window, m.model_context_length),
						positive(m.max_tokens),
						m.model_type === "vlm",
					),
				);
		}
	} catch {
		// Fall through to the plain listing.
	}
	const list = await getJson<{ data?: ListEntry[] }>(`${baseUrl}/models`, apiKey);
	return (list.data ?? [])
		.filter(m => m.id !== "MarkItDown")
		.map(m => toModel(m.id, positive(m.max_model_len), undefined, false));
}

export default function (pi: Pi): void {
	const port = process.env.OMP_SBX_OMLX_PORT ?? "8000";
	const baseUrl = `http://host.docker.internal:${port}/v1`;

	pi.registerProvider(PROVIDER, {
		baseUrl,
		// omp reads this as an env var name first. oMLX without a key accepts any
		// bearer on its loopback bind, so the literal name is a working fallback
		// when OMLX_API_KEY is unset - and it keeps the provider from being
		// treated as one with no credentials at all.
		apiKey: "OMLX_API_KEY",
		api: "openai-completions",
		authHeader: true,
		fetchDynamicModels: apiKey => discover(baseUrl, apiKey),
	});
}
