import Anthropic from "@anthropic-ai/sdk";
import {logger} from "firebase-functions";
import {CallableRequest, HttpsError} from "firebase-functions/v2/https";
import {
  DocumentSnapshot,
  FieldPath,
  FieldValue,
  getFirestore,
} from "firebase-admin/firestore";
import {checkIfAdminAndThrow} from "../utils/utils";
import {anthropicApiKey} from "./studyAssistant";
import {tidyByRules, withoutFootnotes} from "../utils/tidyRules";

/*
 * Tidies card explanations with Claude, for admins.
 *
 *  1. previewTidy: a few cards are rewritten at once and shown before/after
 *     (nothing is saved).
 *  2. startTidy: every card of a pack that needs it goes into one Message
 *     Batch (half price, usually done within an hour).
 *  3. checkTidy: shows progress; when the batch is done, each rewrite is
 *     checked and saved as a draft ("ready", or "needs a look" when a check
 *     failed).
 *  4. listTidy / setTidyState: the admin reads the drafts and can skip any.
 *  5. applyTidy: ready drafts replace the cards' answers (and the students'
 *     copies). The old answer stays in the draft, so undoTidy puts it back.
 */

export const tidyModel = "claude-opus-5-5";
const jobsCollection = "tidy_jobs";
const draftsCollection = "cards";
/** Cards written per applyTidy / undoTidy call (the app calls again). */
const applyChunk = 250;
/** Batch API prices are half the normal ones (USD per million tokens). */
const batchInputPrice = 2;
const batchOutputPrice = 10;

export type DraftState =
  "ready" | "flagged" | "failed" | "skipped" | "applied" | "undone" |
  "changed";

// ---------------------------------------------------------------- prompt

export const tidyPrompt = `You tidy the explanation (back side) of a \
neonatology board-review flashcard. You change the layout and wording only; \
the medical content must stay exactly the same.

Content rules (most important):
- Keep every fact, number, unit, dose, percentage, gene, eponym, reference \
and the correct answer. Never change a value. Never add facts, advice or \
anything from your own knowledge. If two parts disagree, keep both.
- Remove repetition. These cards often say the same thing several times \
(for example under "Explanation", "Reasoning", "Key clues" and "Official \
answer explanation"). Keep each point once. Prefer the wording of the \
official/source explanation, and keep any extra detail that only another \
copy had.
- Remove filler that carries no fact: "Therefore B is correct", "Not \
separately explained in the answer PDF", "Question asks which statement is \
correct", restating the question, empty headings, emoji, and quote marks \
wrapped around ordinary words (write Definition, not "Definition").

Layout, in this order (leave out a part that would be empty):
**Correct answer: X.** the answer text, exactly as given (first line)
**Explanation**
  short paragraphs or bullets: why the answer is right, key mechanism
**Why the other options are wrong**
  one bullet per option that has a real reason: • **A.** reason
**Key facts**
  bullets for definitions, numbers, pearls, "what would change the answer"
**Source**
  the reference lines, unchanged
If the card is not a multiple-choice question, skip the "Correct answer" and \
"Why the other options are wrong" parts and use the same style for the rest.

Formatting (the app only understands these):
- **bold** for the part titles above and for a few key terms. No other \
Markdown: no #, no *single stars*, no _underscores_, no backticks, no HTML.
- Bullets: a line starting with "• ". Steps: lines starting with "1. ", \
"2. "... Put a blank line between parts.
- Tables, when 2 or more things are compared on the same features \
(disorders vs gene/inheritance/findings, stages, classifications, \
drug doses): a header row, then a separator row, then data rows, e.g.
| Disorder | Gene | Inheritance |
|---|---|---|
| Alagille | JAG1 | AD |
  At most 4 columns, short cells, never a table with one data row.
- Equations: each on its own line, the name in bold, with × ÷ − ≥ ≤ → and \
[sub]..[/sub] / [sup]..[/sup] (e.g. P[sub]a[/sub]O[sub]2[/sub], \
10[sup]9[/sup]/L). A worked calculation goes as numbered steps with the \
result in bold.
- Keep picture lines like ![image](https://...) exactly as they are, where \
they were. Keep anything inside {curly braces} exactly as it is.

If the explanation argues for a different option than the one marked as the \
correct answer, keep the marked answer line unchanged and add a last line: \
**Check:** the explanation supports option X, but the card marks option Y.

Reply with the tidied explanation only, nothing before or after it. If it is \
already clean and well laid out, return it with as few changes as possible.`;

/**
 * The message Claude gets for one card.
 * @param {string} question The card's question (context only).
 * @param {string} answer The explanation to tidy.
 * @return {string} The user message.
 */
export function tidyMessage(question: string, answer: string): string {
  return `Question (for context only, do not rewrite it):\n${question}\n\n` +
    `Explanation to tidy:\n${answer}`;
}

/**
 * The request for one card (the same for a preview and for a batch).
 * @param {string} question The card's question.
 * @param {string} answer The card's answer.
 * @return {object} Messages API parameters.
 */
export function tidyParams(question: string, answer: string) {
  return {
    model: tidyModel,
    max_tokens: 16000,
    // A layout job: low effort keeps it quick and cheap.
    output_config: {effort: "low" as const},
    system: [{
      type: "text" as const,
      text: tidyPrompt,
      cache_control: {type: "ephemeral" as const},
    }],
    messages: [{
      role: "user" as const,
      content: tidyMessage(question, answer),
    }],
  };
}

// ---------------------------------------------------------------- checks

const aiHeadings = new RegExp(
  // Plain-text headings (a tidied card's headings are bold).
  "^[ \\t]*(?:[\\u{1F300}-\\u{1FAFF}\\u2600-\\u27BF]\\s*)?" +
  "(Topic|Explanation|Key clues|Reasoning|Core review|Core concept|" +
  "Why the other options are wrong|Why other options are wrong|" +
  "What would change the answer|Pearls|Official answer explanation|" +
  "KEY CLUES|STEP-BY-STEP|WHY THE CORRECT|WHY OTHER|CORE)",
  "imu",
);

/**
 * Whether an explanation looks messy: the AI layout with plain-text
 * headings, repeated sentences, emoji, or quote marks around single words.
 * @param {string} answer The card's answer.
 * @return {boolean} True if it would benefit from tidying.
 */
export function needsTidy(answer: string): boolean {
  if (!answer || answer.length < 80) return false;
  if (aiHeadings.test(answer)) return true;
  if (/[\u{1F300}-\u{1FAFF}\u2705\u274C]/u.test(answer)) return true;
  if (/(?:^|\s)"[A-Za-z][\w/ -]{0,30}":?/m.test(answer)) return true;
  const seen = new Set<string>();
  for (const sentence of sentences(answer)) {
    if (sentence.length < 40) continue;
    if (seen.has(sentence)) return true;
    seen.add(sentence);
  }
  return false;
}

/**
 * Sentences of a text, simplified for comparing.
 * @param {string} text Any text.
 * @return {string[]} Lowercase sentences without markup.
 */
function sentences(text: string): string[] {
  return text
    .replace(/\*\*|__|\[\/?\w+(?:=[^\]]*)?\]/g, "")
    .split(/(?<=[.!?])\s+|\n+/)
    .map((s) => s.toLowerCase().replace(/[^a-z0-9%.]+/g, " ").trim())
    .filter(Boolean);
}

/**
 * Numbers in a text (outside picture links), e.g. "3.5", "120", "10".
 * @param {string} text Any text.
 * @return {Set<string>} The numbers.
 */
function numbersIn(text: string): Set<string> {
  const withoutLinks = withoutFootnotes(text)
    .replace(/!\[[^\]\n]*\]\([^)\s]+\)/g, " ")
    // Step numbers ("1. ", "2) ") are layout, not facts.
    .replace(/^\s*\d{1,2}[.)]\s/gm, " ");
  const found = new Set<string>();
  for (const m of withoutLinks.matchAll(/\d+(?:[.,]\d+)?/g)) {
    found.add(m[0].replace(",", ".").replace(/^0+(?=\d)/, ""));
  }
  return found;
}

/**
 * Longer words (likely medical terms), lowercase.
 * @param {string} text Any text.
 * @return {Set<string>} The words.
 */
function termsIn(text: string): Set<string> {
  const words = text.toLowerCase().match(/[a-z][a-z-]{6,}/g) ?? [];
  return new Set(words.filter((w) => !layoutWords.has(w)));
}

/** Headings and everyday words a tidy rewrite may drop. */
const layoutWords = new Set(`reasoning explanation explanations official
options separately explained whereas involves therefore described describes
question questions statement statements correct incorrect answer answers
because however typically including presentation definition mechanism
pathophysiology diagnostics management prognosis relevant concept clues
pearls references reference article document consistent accurate
mentioned highlights discussion although between without another compared
usually generally specific classic classically typical overall particular
important clinical clinically patients patient infants neonates newborn
newborns stem's step-by-step reasoning core review summary because
emphasizes emphasized indicates indicated suggests suggest supports support
selected choice choices listed listing remaining answer's change changes
contrast instead following regarding considered consider likely unlikely
already directly strongly actually exactly simply really described
explicitly mention mentions state states stated asked asking key-clues
what-would-change`.split(/\s+/));

const imageLink = /!\[[^\]\n]*\]\((https?:\/\/[^\s)]+)\)/g;

/**
 * Checks a rewrite against the original, so a rewrite that lost or added
 * content is not applied without the admin looking at it.
 * @param {string} before The original explanation.
 * @param {string} after The rewrite.
 * @param {string} question The card's question.
 * @return {string[]} Problems found (empty when it looks safe).
 */
export function checkRewrite(
  before: string,
  after: string,
  question = "",
): string[] {
  const problems: string[] = [];
  if (!after.trim()) return ["The rewrite is empty."];

  // What the question says may be left out of the explanation.
  const afterNumbers = new Set([...numbersIn(after), ...numbersIn(question)]);
  const lost = [...numbersIn(before)].filter((n) => !afterNumbers.has(n));
  if (lost.length) {
    problems.push(`Numbers missing: ${lost.slice(0, 8).join(", ")}` +
      (lost.length > 8 ? ` (+${lost.length - 8} more)` : ""));
  }

  const afterImages = new Set([...after.matchAll(imageLink)].map((m) => m[1]));
  const lostImages = [...before.matchAll(imageLink)]
    .filter((m) => !afterImages.has(m[1]));
  if (lostImages.length) problems.push("A picture was removed.");

  const braces = (t: string) => (t.match(/[{}]/g) ?? []).length;
  if (braces(before) !== braces(after)) {
    problems.push("Text in {curly braces} changed.");
  }

  const correct = before.match(/Correct answer:?\s*\**\s*([A-H])\b/i);
  if (correct) {
    const kept = after.match(/Correct answer:?\s*\**\s*([A-H])\b/i);
    if (!kept || kept[1].toUpperCase() !== correct[1].toUpperCase()) {
      problems.push(`The correct answer (${correct[1]}) isn't kept.`);
    }
  }

  const afterTerms = new Set([...termsIn(after), ...termsIn(question)]);
  const terms = [...termsIn(before)];
  const missingTerms = terms.filter((t) => !afterTerms.has(t));
  if (terms.length >= 10 && missingTerms.length >= 3 &&
      missingTerms.length / terms.length > 0.2) {
    problems.push("Some wording was dropped: " +
      missingTerms.slice(0, 6).join(", ") + ".");
  }

  const check = after.match(/\*\*Check:\*\*\s*([^\n]*)/);
  if (check && !/\*\*Check:\*\*/.test(before)) {
    problems.push(`The AI found a contradiction: ${check[1].trim()}`);
  }

  if (after.length > before.length * 1.25 + 200) {
    problems.push("Longer than the original (text may have been added).");
  }
  if (/<\/?[a-z][^>]*>|^#{1,6}\s|```/m.test(after)) {
    problems.push("Has formatting the app can't show.");
  }
  return problems;
}

/**
 * The reply's text (without Claude's thinking).
 * @param {object} message A Messages API response.
 * @return {string} The text.
 */
export function replyText(
  message: {content: Array<{type: string; text?: string}>},
): string {
  return message.content
    .filter((b) => b.type === "text")
    .map((b) => b.text ?? "")
    .join("\n")
    .trim();
}

/**
 * A rough price for tidying some cards with the batch API.
 * @param {Array<{question: string, answer: string}>} cards The cards.
 * @return {number} US dollars.
 */
export function estimateUsd(
  cards: Array<{question: string; answer: string}>,
): number {
  let input = 0;
  let output = 0;
  for (const card of cards) {
    const answerTokens = card.answer.length / 3.6;
    input += 1100 + (card.question.length + card.answer.length) / 3.6;
    // The rewrite is a bit shorter than the original, plus some thinking.
    output += answerTokens * 0.9 + 500;
  }
  return (input * batchInputPrice + output * batchOutputPrice) / 1e6;
}

// ---------------------------------------------------------------- helpers

type Card = {id: string; question: string; answer: string};

/**
 * The pack's cards (id, question, answer).
 * @param {string} packId The pack.
 * @return {Promise<Card[]>} Its cards.
 */
async function packCards(packId: string): Promise<Card[]> {
  const snapshot = await getFirestore().collection("flashcards")
    .where("packId", "==", packId)
    .select("question", "answer")
    .get();
  return snapshot.docs.map((doc) => ({
    id: doc.id,
    question: String(doc.get("question") ?? ""),
    answer: String(doc.get("answer") ?? ""),
  }));
}

/**
 * The cards a run would tidy.
 * @param {Card[]} cards The pack's cards.
 * @param {boolean} all Every card with an explanation, not only messy ones.
 * @return {Card[]} The cards to tidy.
 */
export function cardsToTidy(cards: Card[], all: boolean): Card[] {
  return cards.filter((card) =>
    card.answer.trim().length >= 80 && (all || needsTidy(card.answer)));
}

function packIdOf(request: CallableRequest): string {
  const packId = request.data?.packId;
  if (typeof packId !== "string" || !packId) {
    throw new HttpsError("invalid-argument", "Choose a pack first.");
  }
  return packId;
}

/**
 * The cleanup method: "rules" is free, no AI (the default); "ai" has
 * Claude rewrite.
 * @param {CallableRequest} request Has mode.
 * @return {string} The mode.
 */
function modeOf(request: CallableRequest): "rules" | "ai" {
  return request.data?.mode === "ai" ? "ai" : "rules";
}

/**
 * The cards the free (no-AI) cleanup changes, with their new text.
 * @param {Card[]} cards The pack's cards.
 * @return {Array<object>} Cards it would change, with `after`.
 */
export function rulesDrafts(cards: Card[]): Array<Card & {after: string}> {
  const out: Array<Card & {after: string}> = [];
  for (const card of cards) {
    if (card.answer.trim().length < 80) continue;
    const after = tidyByRules(card.answer, card.question);
    if (after.trim() && after !== card.answer) out.push({...card, after});
  }
  return out;
}

function jobIdOf(request: CallableRequest): string {
  const jobId = request.data?.jobId;
  if (typeof jobId !== "string" || !jobId) {
    throw new HttpsError("invalid-argument", "jobId is required.");
  }
  return jobId;
}

function client(): Anthropic {
  return new Anthropic({apiKey: anthropicApiKey.value(), timeout: 300 * 1000});
}

/**
 * The AI's errors as messages the admin can act on.
 * @param {unknown} error What went wrong.
 * @return {HttpsError} The error for the app.
 */
function aiError(error: unknown): HttpsError {
  if (error instanceof HttpsError) return error;
  logger.error("Tidy explanations failed", {error});
  if (error instanceof Anthropic.AuthenticationError) {
    return new HttpsError("failed-precondition",
      "The AI key isn't set up correctly (ANTHROPIC_API_KEY).");
  }
  if (error instanceof Anthropic.RateLimitError) {
    return new HttpsError("resource-exhausted",
      "The AI is busy right now. Try again in a minute.");
  }
  if (error instanceof Anthropic.APIError) {
    return new HttpsError("unavailable",
      `The AI couldn't do it (${error.status ?? "no connection"}): ` +
      `${error.message}`.slice(0, 300));
  }
  const message = (error as any)?.message;
  return new HttpsError("internal", message || "Internal error");
}

function jobView(doc: DocumentSnapshot) {
  const data = doc.data() ?? {};
  const created = data.createdAt?.toMillis?.();
  return {
    jobId: doc.id,
    packId: data.packId,
    packName: data.packName ?? "",
    status: data.status,
    total: data.total ?? 0,
    counts: data.counts ?? {},
    estimateUsd: data.estimateUsd ?? 0,
    mode: data.mode ?? "ai",
    createdMs: typeof created === "number" ? created : null,
    error: data.error ?? null,
  };
}

// ---------------------------------------------------------------- handlers

/**
 * How many cards of a pack would be tidied, and roughly what it costs.
 * Also lists the pack's recent cleanup runs.
 * @param {CallableRequest} request {packId, all?}.
 * @return {Promise<object>} {total, toTidy, estimateUsd, jobs}.
 */
export async function tidyOverviewHandler(request: CallableRequest) {
  checkIfAdminAndThrow(request.auth);
  const packId = packIdOf(request);
  const all = request.data?.all === true;
  const [cards, jobs] = await Promise.all([
    packCards(packId),
    getFirestore().collection(jobsCollection)
      .where("packId", "==", packId)
      .get(),
  ]);
  const chosen = modeOf(request) === "rules" ?
    rulesDrafts(cards) : cardsToTidy(cards, all);
  const views = jobs.docs.map(jobView)
    .sort((a, b) => (b.createdMs ?? 0) - (a.createdMs ?? 0))
    .slice(0, 10);
  return {
    total: cards.length,
    toTidy: chosen.length,
    estimateUsd: modeOf(request) === "rules" ? 0 :
      Math.round(estimateUsd(chosen) * 100) / 100,
    jobs: views,
  };
}

/**
 * Tidies a few cards straight away and returns them before/after.
 * Nothing is saved.
 * @param {CallableRequest} request {packId, count?, cardIds?, all?}.
 * @return {Promise<object>} {cards: [{id, question, before, after,
 *   problems}]}.
 */
export async function previewTidyHandler(request: CallableRequest) {
  checkIfAdminAndThrow(request.auth);
  const packId = packIdOf(request);
  const count = Math.min(Math.max(Number(request.data?.count) || 3, 1), 5);
  const wanted: string[] = Array.isArray(request.data?.cardIds) ?
    request.data.cardIds.filter((id: unknown) => typeof id === "string") : [];

  const cards = await packCards(packId);
  if (modeOf(request) === "rules") {
    const ids = new Set(wanted);
    const pool = rulesDrafts(wanted.length ?
      cards.filter((card) => ids.has(card.id)) : cards);
    const picked: typeof pool = [];
    while (picked.length < count && pool.length) {
      picked.push(pool.splice(Math.floor(Math.random() * pool.length), 1)[0]);
    }
    if (!picked.length) {
      throw new HttpsError("not-found", "No cards in this pack need tidying.");
    }
    return {
      cards: picked.map((card) => ({
        id: card.id,
        question: card.question,
        before: card.answer,
        after: card.after,
        problems: checkRewrite(card.answer, card.after, card.question),
      })),
    };
  }
  let chosen: Card[];
  if (wanted.length) {
    const ids = new Set(wanted);
    chosen = cards.filter((card) => ids.has(card.id)).slice(0, count);
  } else {
    const pool = cardsToTidy(cards, request.data?.all === true);
    chosen = [];
    while (chosen.length < count && pool.length) {
      const i = Math.floor(Math.random() * pool.length);
      chosen.push(pool.splice(i, 1)[0]);
    }
  }
  if (!chosen.length) {
    throw new HttpsError("not-found", "No cards in this pack need tidying.");
  }

  const ai = client();
  try {
    const results = await Promise.all(chosen.map(async (card) => {
      const response = await ai.beta.messages.create({
        ...tidyParams(card.question, card.answer),
        betas: ["server-side-fallback-2026-07-01"],
        // If Claude declines (a safety check), another model answers.
        fallbacks: "default",
      });
      const after = response.stop_reason === "refusal" ? "" : replyText(response);
      const problems = response.stop_reason === "refusal" ?
        ["The AI declined this card."] :
        response.stop_reason === "max_tokens" ?
          ["The rewrite was cut off."] :
          checkRewrite(card.answer, after, card.question);
      logger.info("Tidy preview", {card: card.id, usage: response.usage});
      return {
        id: card.id,
        question: card.question,
        before: card.answer,
        after,
        problems,
      };
    }));
    return {cards: results};
  } catch (error) {
    throw aiError(error);
  }
}

/**
 * Starts tidying a pack: its cards go to Claude in one batch.
 * @param {CallableRequest} request {packId, all?}.
 * @return {Promise<object>} The new run.
 */
export async function startTidyHandler(request: CallableRequest) {
  checkIfAdminAndThrow(request.auth);
  const packId = packIdOf(request);
  const db = getFirestore();

  const running = await db.collection(jobsCollection)
    .where("packId", "==", packId)
    .get();
  if (running.docs.some((doc) =>
    ["running", "collecting"].includes(doc.get("status")))) {
    throw new HttpsError("failed-precondition",
      "A cleanup of this pack is already running.");
  }

  const [cards, pack] = await Promise.all([
    packCards(packId),
    db.collection("packs").doc(packId).get(),
  ]);
  if (modeOf(request) === "rules") {
    return startRulesJob(packId, String(pack.get("name") ?? ""), cards,
      request.auth.uid);
  }
  const chosen = cardsToTidy(cards, request.data?.all === true);
  if (!chosen.length) {
    throw new HttpsError("not-found", "No cards in this pack need tidying.");
  }

  // Requests must stay under the batch limits (100,000 and 256 MB).
  const groups: Card[][] = [];
  let group: Card[] = [];
  let size = 0;
  for (const card of chosen) {
    const bytes = (card.question.length + card.answer.length) * 3 + 12000;
    if (group.length >= 50000 || size + bytes > 150 * 1024 * 1024) {
      groups.push(group);
      group = [];
      size = 0;
    }
    group.push(card);
    size += bytes;
  }
  if (group.length) groups.push(group);

  const jobRef = db.collection(jobsCollection).doc();
  try {
    const ai = client();
    const batchIds: string[] = [];
    for (const cardsInBatch of groups) {
      const batch = await ai.messages.batches.create({
        requests: cardsInBatch.map((card) => ({
          custom_id: card.id,
          params: tidyParams(card.question, card.answer),
        })),
      });
      batchIds.push(batch.id);
    }
    await jobRef.set({
      packId,
      packName: String(pack.get("name") ?? ""),
      status: "running",
      batchIds,
      total: chosen.length,
      counts: {},
      estimateUsd: Math.round(estimateUsd(chosen) * 100) / 100,
      createdAt: FieldValue.serverTimestamp(),
      createdBy: request.auth.uid,
    });
    logger.info("Tidy started", {job: jobRef.id, packId, cards: chosen.length});
    return jobView(await jobRef.get());
  } catch (error) {
    throw aiError(error);
  }
}

/**
 * The free cleanup: drafts are made at once (no AI), ready to review.
 * @param {string} packId The pack.
 * @param {string} packName Its name.
 * @param {Card[]} cards Its cards.
 * @param {string} uid The admin.
 * @return {Promise<object>} The run.
 */
async function startRulesJob(
  packId: string,
  packName: string,
  cards: Card[],
  uid: string,
) {
  const drafts = rulesDrafts(cards);
  if (!drafts.length) {
    throw new HttpsError("not-found", "No cards in this pack need tidying.");
  }
  const db = getFirestore();
  const jobRef = db.collection(jobsCollection).doc();
  await jobRef.set({
    packId,
    packName,
    mode: "rules",
    status: "collecting",
    batchIds: [],
    total: drafts.length,
    counts: {},
    estimateUsd: 0,
    createdAt: FieldValue.serverTimestamp(),
    createdBy: uid,
  });
  const counts: Record<string, number> = {};
  const writer = db.bulkWriter();
  for (const card of drafts) {
    const problems = checkRewrite(card.answer, card.after, card.question);
    const state: DraftState = problems.length ? "flagged" : "ready";
    counts[state] = (counts[state] ?? 0) + 1;
    writer.set(jobRef.collection(draftsCollection).doc(card.id), {
      question: card.question.slice(0, 1500),
      before: card.answer,
      after: card.after,
      problems,
      state,
    });
  }
  await writer.close();
  await jobRef.update({status: "ready", counts});
  logger.info("Free tidy ready", {job: jobRef.id, packId, counts});
  return jobView(await jobRef.get());
}

/**
 * How a run is going. When Claude has finished, the rewrites are checked
 * and saved as drafts.
 * @param {CallableRequest} request {jobId}.
 * @return {Promise<object>} The run, with `progress` while it runs.
 */
export async function checkTidyHandler(request: CallableRequest) {
  checkIfAdminAndThrow(request.auth);
  const db = getFirestore();
  const jobRef = db.collection(jobsCollection).doc(jobIdOf(request));
  const job = await jobRef.get();
  if (!job.exists) throw new HttpsError("not-found", "Run not found.");
  if (job.get("status") !== "running") return jobView(job);

  const ai = client();
  const batchIds: string[] = job.get("batchIds") ?? [];
  let done = 0;
  let ended = true;
  try {
    for (const id of batchIds) {
      const batch = await ai.messages.batches.retrieve(id);
      const c = batch.request_counts;
      done += c.succeeded + c.errored + c.canceled + c.expired;
      if (batch.processing_status !== "ended") ended = false;
    }
  } catch (error) {
    throw aiError(error);
  }
  if (!ended) {
    return {...jobView(job), progress: done};
  }

  // Only one call collects the results.
  const claimed = await db.runTransaction(async (tx) => {
    const fresh = await tx.get(jobRef);
    if (fresh.get("status") !== "running") return false;
    tx.update(jobRef, {status: "collecting"});
    return true;
  });
  if (!claimed) return jobView(await jobRef.get());

  try {
    const counts = await collectResults(ai, jobRef.id, batchIds);
    await jobRef.update({status: "ready", counts});
    logger.info("Tidy results saved", {job: jobRef.id, counts});
  } catch (error) {
    await jobRef.update({status: "running"});
    throw aiError(error);
  }
  return jobView(await jobRef.get());
}

/**
 * Saves Claude's rewrites as drafts, checked against the cards.
 * @param {Anthropic} ai The API client.
 * @param {string} jobId The run.
 * @param {string[]} batchIds Its batches.
 * @return {Promise<Record<string, number>>} Drafts per state.
 */
async function collectResults(
  ai: Anthropic,
  jobId: string,
  batchIds: string[],
): Promise<Record<string, number>> {
  const db = getFirestore();
  const drafts = db.collection(jobsCollection).doc(jobId)
    .collection(draftsCollection);
  const counts: Record<string, number> = {};
  const writer = db.bulkWriter();

  for (const batchId of batchIds) {
    // The cards as they are now (the "before" that undo restores).
    const results: Array<{id: string; after: string; error?: string}> = [];
    for await (const item of await ai.messages.batches.results(batchId)) {
      const result = item.result;
      if (result.type === "succeeded") {
        const message = result.message;
        if (message.stop_reason === "refusal") {
          results.push({id: item.custom_id, after: "",
            error: "The AI declined this card."});
        } else if (message.stop_reason === "max_tokens") {
          results.push({id: item.custom_id, after: "",
            error: "The rewrite was cut off."});
        } else {
          results.push({id: item.custom_id, after: replyText(message)});
        }
      } else {
        results.push({id: item.custom_id, after: "",
          error: result.type === "errored" ?
            `The AI failed on this card (${result.error.error.type}).` :
            `The AI didn't get to this card (${result.type}).`});
      }
    }

    for (let i = 0; i < results.length; i += 300) {
      const chunk = results.slice(i, i + 300);
      const snaps = await db.getAll(
        ...chunk.map((r) => db.collection("flashcards").doc(r.id)));
      chunk.forEach((r, j) => {
        const card = snaps[j];
        const before = String(card.get("answer") ?? "");
        const problems = r.error ? [r.error] :
          checkRewrite(before, r.after, String(card.get("question") ?? ""));
        const state: DraftState = !card.exists || r.error ? "failed" :
          problems.length ? "flagged" : "ready";
        counts[state] = (counts[state] ?? 0) + 1;
        writer.set(drafts.doc(r.id), {
          question: String(card.get("question") ?? "").slice(0, 1500),
          before,
          after: r.after,
          problems,
          state,
        });
      });
    }
  }
  await writer.close();
  return counts;
}

/**
 * A page of a run's drafts.
 * @param {CallableRequest} request {jobId, state, after?, limit?}.
 * @return {Promise<object>} {cards, next}.
 */
export async function listTidyHandler(request: CallableRequest) {
  checkIfAdminAndThrow(request.auth);
  const jobId = jobIdOf(request);
  const state = String(request.data?.state ?? "ready");
  const limit = Math.min(Math.max(Number(request.data?.limit) || 20, 1), 50);
  let query = getFirestore().collection(jobsCollection).doc(jobId)
    .collection(draftsCollection)
    .where("state", "==", state)
    .orderBy(FieldPath.documentId())
    .limit(limit);
  if (typeof request.data?.after === "string" && request.data.after) {
    query = query.startAfter(request.data.after);
  }
  const snapshot = await query.get();
  return {
    cards: snapshot.docs.map((doc) => ({
      id: doc.id,
      question: doc.get("question") ?? "",
      before: doc.get("before") ?? "",
      after: doc.get("after") ?? "",
      problems: doc.get("problems") ?? [],
      state: doc.get("state"),
    })),
    next: snapshot.size === limit ? snapshot.docs[snapshot.size - 1].id : null,
  };
}

/**
 * Skips a draft, or uses one that needed a look (or was skipped).
 * @param {CallableRequest} request {jobId, cardId, state: "skipped"|"ready"}.
 * @return {Promise<object>} The run's counts.
 */
export async function setTidyStateHandler(request: CallableRequest) {
  checkIfAdminAndThrow(request.auth);
  const jobId = jobIdOf(request);
  const cardId = request.data?.cardId;
  const state = request.data?.state;
  if (typeof cardId !== "string" || !["skipped", "ready"].includes(state)) {
    throw new HttpsError("invalid-argument", "cardId and state are required.");
  }
  const db = getFirestore();
  const jobRef = db.collection(jobsCollection).doc(jobId);
  const draftRef = jobRef.collection(draftsCollection).doc(cardId);
  return db.runTransaction(async (tx) => {
    const [job, draft] = await tx.getAll(jobRef, draftRef);
    if (!draft.exists) throw new HttpsError("not-found", "Card not found.");
    const from = draft.get("state") as DraftState;
    if (!["ready", "flagged", "skipped"].includes(from)) {
      throw new HttpsError("failed-precondition",
        "This card was already applied.");
    }
    if (state === "ready" && !String(draft.get("after") ?? "").trim()) {
      throw new HttpsError("failed-precondition", "There is no rewrite.");
    }
    const counts: Record<string, number> = {...(job.get("counts") ?? {})};
    if (from !== state) {
      counts[from] = Math.max(0, (counts[from] ?? 1) - 1);
      counts[state] = (counts[state] ?? 0) + 1;
      tx.update(draftRef, {state});
      tx.update(jobRef, {counts});
    }
    return {counts};
  });
}

/**
 * Writes answers to cards, the students' copies of them and their reports.
 * @param {Map<string, string>} answers Card id → new answer.
 */
async function writeAnswers(answers: Map<string, string>) {
  if (!answers.size) return;
  const db = getFirestore();
  const writer = db.bulkWriter();
  for (const [id, answer] of answers) {
    writer.update(db.collection("flashcards").doc(id), {answer});
  }
  const ids = [...answers.keys()];
  const chunks: string[][] = [];
  for (let i = 0; i < ids.length; i += 30) chunks.push(ids.slice(i, i + 30));
  await Promise.all(chunks.map(async (chunk) => {
    const [progress, reports] = await Promise.all([
      db.collection("fcp_data")
        .where("flashcardId", "in", chunk)
        .select("flashcardId")
        .get(),
      db.collection("flashcard_reports")
        .where(FieldPath.documentId(), "in", chunk)
        .select()
        .get(),
    ]);
    for (const doc of progress.docs) {
      const answer = answers.get(doc.get("flashcardId") as string);
      if (answer !== undefined) {
        writer.update(doc.ref, {"flashcardSnapshot.answer": answer});
      }
    }
    for (const doc of reports.docs) {
      const answer = answers.get(doc.id);
      if (answer !== undefined) {
        writer.update(doc.ref, {"flashcardSnapshot.answer": answer});
      }
    }
  }));
  await writer.close();
}

/**
 * Moves drafts from one state to another, writing the given side of each
 * to its card. A card someone edited since is left alone ("changed").
 * @param {string} jobId The run.
 * @param {DraftState} from Drafts in this state.
 * @param {DraftState} to Their new state.
 * @param {"after"|"before"} write The text to put on the card.
 * @param {"before"|"after"} expect The text the card must still have.
 * @return {Promise<object>} {done, changed, remaining, counts}.
 */
async function moveDrafts(
  jobId: string,
  from: DraftState,
  to: DraftState,
  write: "after" | "before",
  expect: "before" | "after",
) {
  const db = getFirestore();
  const jobRef = db.collection(jobsCollection).doc(jobId);
  const job = await jobRef.get();
  if (!job.exists) throw new HttpsError("not-found", "Run not found.");
  if (job.get("status") !== "ready") {
    throw new HttpsError("failed-precondition", "The run isn't finished yet.");
  }

  const drafts = await jobRef.collection(draftsCollection)
    .where("state", "==", from)
    .limit(applyChunk)
    .get();
  const cards = drafts.empty ? [] : await db.getAll(
    ...drafts.docs.map((d) => db.collection("flashcards").doc(d.id)));

  const answers = new Map<string, string>();
  const states = new Map<string, DraftState>();
  drafts.docs.forEach((draft, i) => {
    const card = cards[i];
    const current = String(card?.get("answer") ?? "");
    if (!card?.exists || current !== draft.get(expect)) {
      states.set(draft.id, "changed");
    } else {
      answers.set(draft.id, String(draft.get(write)));
      states.set(draft.id, to);
    }
  });

  await writeAnswers(answers);

  const writer = db.bulkWriter();
  const counts: Record<string, number> = {...(job.get("counts") ?? {})};
  for (const [id, state] of states) {
    writer.update(jobRef.collection(draftsCollection).doc(id), {state});
    counts[from] = Math.max(0, (counts[from] ?? 1) - 1);
    counts[state] = (counts[state] ?? 0) + 1;
  }
  await writer.close();
  await jobRef.update({counts});

  const remaining = (await jobRef.collection(draftsCollection)
    .where("state", "==", from).count().get()).data().count;
  return {
    done: answers.size,
    changed: drafts.size - answers.size,
    remaining,
    counts,
  };
}

/**
 * Puts the ready rewrites on the cards (a chunk per call: the app calls
 * again while `remaining` > 0).
 * @param {CallableRequest} request {jobId}.
 * @return {Promise<object>} {done, changed, remaining, counts}.
 */
export async function applyTidyHandler(request: CallableRequest) {
  checkIfAdminAndThrow(request.auth);
  const result = await moveDrafts(
    jobIdOf(request), "ready", "applied", "after", "before");
  logger.info("Tidy applied", {job: request.data?.jobId, ...result});
  return result;
}

/**
 * Puts the original answers back on cards this run changed (a chunk per
 * call). Cards edited since are left alone.
 * @param {CallableRequest} request {jobId}.
 * @return {Promise<object>} {done, changed, remaining, counts}.
 */
export async function undoTidyHandler(request: CallableRequest) {
  checkIfAdminAndThrow(request.auth);
  const result = await moveDrafts(
    jobIdOf(request), "applied", "undone", "before", "after");
  logger.info("Tidy undone", {job: request.data?.jobId, ...result});
  return result;
}
