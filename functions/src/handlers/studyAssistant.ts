import Anthropic from "@anthropic-ai/sdk";
import {logger} from "firebase-functions";
import {defineSecret} from "firebase-functions/params";
import {CallableRequest, HttpsError} from "firebase-functions/v2/https";
import {FieldValue, getFirestore} from "firebase-admin/firestore";
import {checkAuthAndThrow} from "../utils/utils";
import {SearchCard, searchData, visibleCards} from "./packAccess";
import {assistantForEveryone} from "./appConfig";
import {
  cleanSessionName,
  FsrsCardData,
  matchesStudied,
  maxSessionSize,
  writeToCustomSession,
} from "./createCustomSession";

/*
 * The AI study assistant: builds exams (custom sessions) from the card bank
 * when asked in plain words, and explains cards. It calls Claude with
 * tools that search the cards the student may see; an exam is only saved
 * when the student taps "Start" in the app (createAssistantExam).
 *
 * The API key is a Firebase secret:
 *   firebase functions:secrets:set ANTHROPIC_API_KEY
 */

export const anthropicApiKey = defineSecret("ANTHROPIC_API_KEY");

export const assistantModel = "claude-opus-5-5";
/** Questions each student may ask per day (UTC). */
export const dailyLimit = 20;
/** Most model calls (each tool round is one) for one question. */
const maxRounds = 10;
/** Most earlier messages sent back with a question. */
const maxHistory = 20;
const maxMessageLength = 6000;
/** Cards a search shows Claude; all matches can still go in an exam. */
const searchShown = 60;

const usageCollection = "ai_assistant_usage";

// ---------------------------------------------------------------- helpers

/**
 * Card text without HTML, with cloze deletions shown as their answer.
 * @param {string} html The card's question or answer.
 * @return {string} Plain text.
 */
export function plainText(html: string): string {
  return (html ?? "")
    .replace(/\{\{c\d+::(.*?)(?:::[^}]*)?\}\}/g, "$1")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/(p|div|li|tr|h\d)>/gi, "\n")
    .replace(/<li[^>]*>/gi, "- ")
    .replace(/<[^>]*>/g, "")
    .replace(/&nbsp;/g, " ")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, "\"")
    .replace(/&#39;|&apos;/g, "'")
    .replace(/&amp;/g, "&")
    .replace(/[ \t]+/g, " ")
    .replace(/\s*\n\s*/g, "\n")
    .trim();
}

/**
 * A tag as the app shows it: "Topic: Thyroid", "Ref: AAP 2024", "Neoreview".
 * @param {string} id The tag id.
 * @return {string} Its name.
 */
export function tagLabel(id: string): string {
  const text = (value: string) =>
    value.replace(/\u2215/g, "/").replace(/__/g, " ").trim();
  if (id.startsWith("topic--")) return `Topic: ${text(id.slice(7))}`;
  if (id.startsWith("ref--")) return `Ref: ${text(id.slice(5))}`;
  return text(id);
}

/**
 * Shortens text to a length, on a word.
 * @param {string} value The text.
 * @param {number} length The most characters.
 * @return {string} The text, with "…" when cut.
 */
function clip(value: string, length: number): string {
  const flat = value.replace(/\s+/g, " ").trim();
  if (flat.length <= length) return flat;
  const cut = flat.slice(0, length);
  const space = cut.lastIndexOf(" ");
  return (space > length * 0.6 ? cut.slice(0, space) : cut) + "…";
}

/**
 * Whether the text has the term. Short terms (TSH, T4, PDA) must be a
 * whole word, so "T4" doesn't match "T45".
 * @param {string} text Lower-case text.
 * @param {string} term Lower-case term.
 * @return {boolean} Whether it matches.
 */
function hasTerm(text: string, term: string): boolean {
  if (term.length >= 5) return text.includes(term);
  const escaped = term.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  return new RegExp(`(^|[^a-z0-9])${escaped}([^a-z0-9]|$)`).test(text);
}

/** A card with its text ready for searching. */
type Indexed = {card: SearchCard; text: string; tagText: string};

const indexCache = new WeakMap<SearchCard[], Indexed[]>();

/**
 * The cards with lower-case text to search (kept while the list is).
 * @param {SearchCard[]} cards The cards.
 * @return {Indexed[]} The searchable cards.
 */
function indexed(cards: SearchCard[]): Indexed[] {
  let index = indexCache.get(cards);
  if (!index) {
    index = cards.map((card) => {
      const tagText = card.tags.map(tagLabel).join(" ").toLowerCase();
      return {
        card,
        tagText,
        text: `${plainText(card.question)}\n${plainText(card.answer)}`
          .toLowerCase(),
      };
    });
    indexCache.set(cards, index);
  }
  return index;
}

/**
 * The cards matching any of the terms (in the text or tags) or having one
 * of the topics, best first: more terms, and matches in the tags, rank
 * higher.
 * @param {SearchCard[]} cards The cards to search.
 * @param {string[]} terms Words or phrases.
 * @param {string[]} topics Topic names (as from list_topics).
 * @return {SearchCard[]} The matches.
 */
export function searchCards(
  cards: SearchCard[],
  terms: string[],
  topics: string[],
): SearchCard[] {
  const wanted = terms.map((t) => t.trim().toLowerCase()).filter(Boolean);
  const topicNames = new Set(
    topics.map((t) => t.trim().toLowerCase().replace(/^topic:\s*/, "")),
  );
  const scored: {card: SearchCard; score: number}[] = [];
  for (const item of indexed(cards)) {
    let score = 0;
    for (const tag of item.card.tags) {
      if (tag.startsWith("topic--") &&
          topicNames.has(tagLabel(tag).slice(7).toLowerCase())) {
        score += 5;
      }
    }
    for (const term of wanted) {
      if (hasTerm(item.tagText, term)) score += 3;
      else if (hasTerm(item.text, term)) score += 1;
    }
    if (score > 0) scored.push({card: item.card, score});
  }
  scored.sort((a, b) => b.score - a.score);
  return scored.map((s) => s.card);
}

/**
 * The day a question counts for (UTC), e.g. "2026-12-18".
 * @param {Date} now The time.
 * @return {string} The day.
 */
export function dayKey(now: Date): string {
  return now.toISOString().slice(0, 10);
}

/**
 * The topics of the cards with how many cards each has, most first.
 * @param {SearchCard[]} cards The cards.
 * @return {string} One topic per line.
 */
function topicList(cards: SearchCard[]): string {
  const counts = new Map<string, number>();
  for (const card of cards) {
    for (const tag of card.tags) {
      if (!tag.startsWith("topic--")) continue;
      const name = tagLabel(tag).slice(7);
      counts.set(name, (counts.get(name) ?? 0) + 1);
    }
  }
  const sorted = [...counts].sort((a, b) => b[1] - a[1]).slice(0, 400);
  if (sorted.length === 0) return "The cards have no topics yet.";
  return sorted.map(([name, count]) => `${name} (${count})`).join("\n");
}

/**
 * One line about a card for search results.
 * @param {SearchCard} card The card.
 * @param {Map<string, string>} packs Pack names by id.
 * @return {string} The line.
 */
function cardLine(card: SearchCard, packs: Map<string, string>): string {
  const tags = card.tags.map(tagLabel).filter((t) => !t.startsWith("Ref:"));
  const about = [
    ...tags.slice(0, 4),
    packs.get(card.packId) ? `pack: ${packs.get(card.packId)}` : "",
  ].filter(Boolean).join("; ");
  return `[${card.id}] (${about}) Q: ${clip(plainText(card.question), 170)}` +
    ` | A: ${clip(plainText(card.answer), 90)}`;
}

/**
 * A card in full for Claude to read.
 * @param {SearchCard} card The card.
 * @param {Map<string, string>} packs Pack names by id.
 * @return {string} Its text.
 */
function cardText(card: SearchCard, packs: Map<string, string>): string {
  return [
    `Card ${card.id}` +
      (packs.get(card.packId) ? ` (pack: ${packs.get(card.packId)})` : ""),
    card.tags.length ? `Tags: ${card.tags.map(tagLabel).join(", ")}` : "",
    `Question:\n${plainText(card.question)}`,
    `Answer:\n${plainText(card.answer)}`,
    card.questionImageUrl || card.answerImageUrl ?
      "(The card has a picture.)" : "",
  ].filter(Boolean).join("\n");
}

// ----------------------------------------------------------------- tools

const tools: Anthropic.Beta.BetaTool[] = [
  {
    name: "search_cards",
    description:
      "Searches the student's card bank (all packs they can open). A card " +
      "matches when its question, answer or tags contain any of the terms, " +
      "or it has one of the topics. Short terms (under 5 letters) match " +
      "whole words only. Returns the number of matches, a search number to " +
      `use in propose_exam, and the best ${searchShown} matches with ` +
      "their ids. Search several times with different words to find " +
      "everything on a subject.",
    input_schema: {
      type: "object",
      properties: {
        terms: {
          type: "array",
          items: {type: "string"},
          description:
            "Words or phrases, any of which may match, e.g. [\"thyroid\", " +
            "\"hypothyroidism\", \"TSH\"].",
        },
        topics: {
          type: "array",
          items: {type: "string"},
          description: "Topic names exactly as list_topics shows them.",
        },
      },
      required: ["terms"],
      additionalProperties: false,
    },
  },
  {
    name: "list_topics",
    description:
      "Lists the topic tags in the student's card bank with how many cards " +
      "each has. Use it to find topics that match a subject.",
    input_schema: {type: "object", properties: {}, additionalProperties: false},
  },
  {
    name: "get_cards",
    description:
      "Reads whole cards (question, answer, tags) by id, up to 10 at once, " +
      "to check whether they fit or to explain them.",
    input_schema: {
      type: "object",
      properties: {
        card_ids: {type: "array", items: {type: "string"}},
      },
      required: ["card_ids"],
      additionalProperties: false,
    },
  },
  {
    name: "propose_exam",
    description:
      "Prepares an exam (a custom study session) for the student to start. " +
      "It is not saved: the app shows a Start button. Give the searches " +
      "whose matches to include and/or single card ids, and card ids to " +
      "leave out. Returns how many cards the exam has. Calling it again " +
      "replaces the earlier proposal.",
    input_schema: {
      type: "object",
      properties: {
        name: {
          type: "string",
          description: "Short exam name, e.g. \"Thyroid disorders\".",
        },
        searches: {
          type: "array",
          items: {type: "integer"},
          description: "Search numbers whose matches to include.",
        },
        card_ids: {
          type: "array",
          items: {type: "string"},
          description: "More cards to include.",
        },
        exclude_card_ids: {
          type: "array",
          items: {type: "string"},
          description: "Cards to leave out (e.g. off-topic matches).",
        },
        which_cards: {
          type: "string",
          enum: [
            "all", "unseen", "studied", "forgotten", "hard", "due",
            "bookmarked",
          ],
          description:
            "Which of those cards, by the student's progress: all; unseen " +
            "(never studied); studied; forgotten (answered Again at least " +
            "once); hard; due (due for review now); bookmarked. " +
            "Default all.",
        },
        max_cards: {
          type: "integer",
          description: "Most cards (picked at random when there are more).",
        },
      },
      required: ["name"],
      additionalProperties: false,
    },
  },
];

const systemPrompt = `You are the study assistant in FlashPedz, a flashcard \
app for pediatrics and neonatology (NICU) exam preparation. You talk with a \
doctor who studies with the app's card bank.

You help in two ways.

1. Building exams. The app calls a custom study session an "exam". When the \
student asks for cards on a subject, find them with search_cards. Search \
several ways: the main term, synonyms, abbreviations and the conditions it \
covers (for "thyroid disorders": thyroid, hypothyroidism, hyperthyroidism, \
TSH, T4, Graves, goiter, and so on). Check list_topics when a topic tag may \
fit. Look at the matches and leave out cards that only mention the subject \
in passing (read them with get_cards when unsure). Then call propose_exam. \
The app shows the student a Start button; nothing is saved until they tap \
it. In your reply, say in a sentence or two what the exam covers and how \
many cards it has. Use only card ids that the tools gave you. If nothing \
matches, say so and suggest other words.

2. Explaining. Explain cards and answer medical questions at the level of a \
pediatric resident or fellow: why the answer is right, the mechanism, why \
tempting alternatives are wrong, and a memory hook when it helps. Start from \
the card's content; when you add knowledge beyond the card, say so. Be \
accurate. If a card looks wrong or outdated, say so plainly and why, and \
suggest reporting it from the card's menu. Mention when sources or \
guidelines disagree.

Write in the language the student uses (English or Arabic). Be concise: \
answer first, then detail only as needed. Use plain text in short \
paragraphs; for lists, start lines with "- "; use **bold** sparingly; no \
tables or headings.`;

// ------------------------------------------------------------ the handler

type ChatMessage = {role: "user" | "assistant"; text: string};

/** An exam Claude prepared, for the app's Start button. */
export type ExamProposal = {name: string; cardIds: string[]};

/**
 * The conversation sent by the app: alternating turns, starting and
 * ending with the student, the most recent ones only.
 * @param {unknown} value The messages sent.
 * @return {ChatMessage[]} The clean messages.
 */
export function cleanHistory(value: unknown): ChatMessage[] {
  if (!Array.isArray(value)) return [];
  const messages: ChatMessage[] = [];
  for (const item of value) {
    const role = item?.role === "assistant" ? "assistant" :
      item?.role === "user" ? "user" : null;
    const text = typeof item?.text === "string" ? item.text.trim() : "";
    if (!role || !text) continue;
    const clipped = text.slice(0, maxMessageLength);
    const last = messages[messages.length - 1];
    if (last?.role === role) last.text += `\n\n${clipped}`;
    else messages.push({role, text: clipped});
  }
  let recent = messages.slice(-maxHistory);
  while (recent.length && recent[0].role !== "user") recent = recent.slice(1);
  if (!recent.length || recent[recent.length - 1].role !== "user") return [];
  return recent;
}

/**
 * Admins may always use the assistant; other signed-in users when an admin
 * opened it to everyone (app_config/assistant).
 * @param {CallableRequest} request The request.
 * @return {Promise<object>} The caller's id and token.
 */
async function checkAccess(request: CallableRequest) {
  checkAuthAndThrow(request.auth);
  const token = request.auth.token as {roles?: unknown; email?: string};
  const roles = Array.isArray(token.roles) ? token.roles : [];
  if (!roles.includes("admin") && !(await assistantForEveryone())) {
    throw new HttpsError(
      "permission-denied",
      "The AI assistant is turned off for now.",
    );
  }
  return {uid: request.auth.uid, token};
}

/**
 * Counts a question for today, or refuses when the student used all.
 * @param {string} uid The student.
 * @return {Promise<number>} Questions used today, this one included.
 */
async function useOneQuestion(uid: string): Promise<number> {
  const db = getFirestore();
  const ref = db.collection(usageCollection).doc(uid);
  const today = dayKey(new Date());
  return db.runTransaction(async (tx) => {
    const data = (await tx.get(ref)).data();
    const used = data?.day === today ? Number(data?.count ?? 0) : 0;
    if (used >= dailyLimit) {
      throw new HttpsError(
        "resource-exhausted",
        `You've used today's ${dailyLimit} AI questions. ` +
          "They renew tomorrow.",
      );
    }
    tx.set(ref, {day: today, count: used + 1, at: FieldValue.serverTimestamp()});
    return used + 1;
  });
}

/**
 * Gives back a question that failed, so it doesn't count.
 * @param {string} uid The student.
 */
async function giveBackQuestion(uid: string) {
  const ref = getFirestore().collection(usageCollection).doc(uid);
  try {
    const data = (await ref.get()).data();
    if (data?.day === dayKey(new Date()) && Number(data?.count) > 0) {
      await ref.update({count: FieldValue.increment(-1)});
    }
  } catch (error) {
    logger.warn("Couldn't give back an AI question", {uid, error});
  }
}

/**
 * The student's progress on their cards, for the exam choices.
 * @param {string} uid The student.
 * @return {Promise<Map<string, object>>} Progress by card id.
 */
async function progressOf(uid: string) {
  const snapshot = await getFirestore().collection("fcp_data")
    .where("profileId", "==", uid)
    .select("flashcardId", "fsrs_card", "ignored", "hasBookmark")
    .get();
  const progress = new Map<string, {
    fsrs: FsrsCardData; ignored: boolean; bookmarked: boolean;
  }>();
  for (const doc of snapshot.docs) {
    progress.set(doc.get("flashcardId") as string, {
      fsrs: doc.get("fsrs_card") ?? {},
      ignored: doc.get("ignored") === true,
      bookmarked: doc.get("hasBookmark") === true,
    });
  }
  return progress;
}

type Progress = Awaited<ReturnType<typeof progressOf>>;

/**
 * Whether a card fits the progress choice.
 * @param {string} id The card.
 * @param {string} which The choice (see propose_exam).
 * @param {Progress} progress The student's progress.
 * @param {Date} now The time.
 * @return {boolean} Whether to keep it.
 */
export function fitsProgress(
  id: string,
  which: string,
  progress: Progress,
  now: Date,
): boolean {
  const card = progress.get(id);
  switch (which) {
  case "unseen":
    return !card;
  case "studied":
    return !!card;
  case "bookmarked":
    return !!card?.bookmarked;
  case "forgotten":
  case "hard":
  case "due":
    return !!card && matchesStudied(card.fsrs, which, now, card.ignored);
  default:
    return true;
  }
}

/**
 * Strings of a list from a tool input.
 * @param {unknown} value The value.
 * @return {string[]} Its strings.
 */
function strings(value: unknown): string[] {
  return Array.isArray(value) ?
    value.filter((v): v is string => typeof v === "string") : [];
}

/**
 * Runs Claude's tools for one question: searches are kept so an exam can
 * include all their matches.
 */
export class AssistantTools {
  readonly searches: string[][] = [];
  proposal: ExamProposal | undefined;
  private progress: Progress | undefined;

  /**
   * @param {SearchCard[]} cards The cards the student may see.
   * @param {Map<string, string>} packs Pack names by id.
   * @param {function} loadProgress Reads the student's progress.
   */
  constructor(
    private readonly cards: SearchCard[],
    private readonly packs: Map<string, string>,
    private readonly loadProgress: () => Promise<Progress>,
  ) {}

  /**
   * Runs a tool.
   * @param {string} name The tool.
   * @param {any} input Its input.
   * @return {Promise<string>} The result for Claude.
   */
  async run(name: string, input: any): Promise<string> {
    switch (name) {
    case "search_cards": {
      const terms = strings(input?.terms);
      const topics = strings(input?.topics);
      if (!terms.length && !topics.length) {
        throw new Error("Give at least one term or topic.");
      }
      const found = searchCards(this.cards, terms, topics);
      this.searches.push(found.map((c) => c.id));
      const number = this.searches.length;
      if (!found.length) return `Search ${number}: no cards match.`;
      const shown = found.slice(0, searchShown);
      return `Search ${number}: ${found.length} cards match` +
        (found.length > shown.length ?
          `, the best ${shown.length} shown` : "") +
        ".\n" + shown.map((c) => cardLine(c, this.packs)).join("\n");
    }
    case "list_topics":
      return topicList(this.cards);
    case "get_cards": {
      const ids = strings(input?.card_ids).slice(0, 10);
      const byId = new Map(this.cards.map((c) => [c.id, c]));
      return ids.map((id) => {
        const card = byId.get(id);
        return card ? cardText(card, this.packs) : `Card ${id}: not found.`;
      }).join("\n\n");
    }
    case "propose_exam": {
      const name = cleanSessionName(input?.name) ?? "AI exam";
      const visible = new Set(this.cards.map((c) => c.id));
      const ids = new Set<string>();
      for (const number of Array.isArray(input?.searches) ?
        input.searches : []) {
        for (const id of this.searches[Number(number) - 1] ?? []) ids.add(id);
      }
      for (const id of strings(input?.card_ids)) {
        if (visible.has(id)) ids.add(id);
      }
      for (const id of strings(input?.exclude_card_ids)) ids.delete(id);
      const which = typeof input?.which_cards === "string" ?
        input.which_cards : "all";
      let chosen = [...ids];
      if (which !== "all") {
        this.progress ??= await this.loadProgress();
        const now = new Date();
        chosen = chosen.filter((id) =>
          fitsProgress(id, which, this.progress!, now));
      }
      const max = Math.min(
        Number.isInteger(input?.max_cards) && input.max_cards > 0 ?
          input.max_cards : maxSessionSize,
        maxSessionSize,
      );
      if (chosen.length > max) {
        chosen = chosen.sort(() => Math.random() - 0.5).slice(0, max);
      }
      if (!chosen.length) {
        this.proposal = undefined;
        return `No cards left with which_cards "${which}". ` +
          "Nothing was proposed.";
      }
      this.proposal = {name, cardIds: chosen};
      return `Exam "${name}" is ready to start with ${chosen.length} ` +
        (chosen.length === 1 ? "card" : "cards") +
        (which !== "all" ? ` (${which} cards only)` : "") + ".";
    }
    default:
      throw new Error(`Unknown tool ${name}`);
    }
  }
}

/**
 * Pack names by id.
 * @return {Promise<Map<string, string>>} The names.
 */
async function packNames(): Promise<Map<string, string>> {
  const data = await searchData();
  return new Map(data.packs.map((p) => [p.id, String(p.data?.name ?? "")]));
}

/**
 * The first message about the card being studied, with its pictures.
 * @param {SearchCard} card The card.
 * @param {Map<string, string>} packs Pack names.
 * @param {boolean} withPictures Whether to send its pictures.
 * @return {Anthropic.Beta.BetaContentBlockParam[]} The content.
 */
function cardContext(
  card: SearchCard,
  packs: Map<string, string>,
  withPictures: boolean,
): Anthropic.Beta.BetaContentBlockParam[] {
  const blocks: Anthropic.Beta.BetaContentBlockParam[] = [{
    type: "text",
    text: `I'm studying this card:\n\n${cardText(card, packs)}`,
  }];
  if (withPictures) {
    for (const url of [card.questionImageUrl, card.answerImageUrl]) {
      if (url && /^https:\/\//.test(url)) {
        blocks.push({type: "image", source: {type: "url", url}});
      }
    }
  }
  return blocks;
}

/**
 * Asks Claude, running its tools until it answers.
 * @param {Anthropic} client The API client.
 * @param {Anthropic.Beta.BetaMessageParam[]} messages The conversation.
 * @param {AssistantTools} runner The tools.
 * @return {Promise<string>} The reply.
 */
async function converse(
  client: Anthropic,
  messages: Anthropic.Beta.BetaMessageParam[],
  runner: AssistantTools,
): Promise<string> {
  for (let round = 0; round < maxRounds; round++) {
    const response = await client.beta.messages.create({
      model: assistantModel,
      max_tokens: 16000,
      betas: ["server-side-fallback-2026-07-01"],
      // If Claude declines (a safety check), another model answers.
      fallbacks: "default",
      output_config: {effort: "high"},
      // The instructions, tools and earlier rounds are cached, so each
      // tool round costs much less.
      cache_control: {type: "ephemeral"},
      system: systemPrompt,
      tools,
      messages,
    });
    logger.info("AI assistant round", {
      round,
      stop: response.stop_reason,
      usage: response.usage,
    });

    const text = response.content
      .filter((b): b is Anthropic.Beta.BetaTextBlock => b.type === "text")
      .map((b) => b.text).join("\n").trim();

    if (response.stop_reason === "refusal") {
      return text ||
        "Sorry, I can't help with that one. Try asking another way.";
    }
    if (response.stop_reason === "pause_turn") {
      messages.push({role: "assistant", content: response.content});
      continue;
    }
    const calls = response.content.filter(
      (b): b is Anthropic.Beta.BetaToolUseBlock => b.type === "tool_use",
    );
    if (response.stop_reason !== "tool_use" || !calls.length) {
      if (response.stop_reason === "max_tokens" && !text) {
        throw new HttpsError("internal", "The answer was too long.");
      }
      return text || "Done.";
    }

    // Keep Claude's turn exactly as sent (its thinking must not change).
    messages.push({role: "assistant", content: response.content});
    const results: Anthropic.Beta.BetaToolResultBlockParam[] = [];
    for (const call of calls) {
      try {
        results.push({
          type: "tool_result",
          tool_use_id: call.id,
          content: await runner.run(call.name, call.input),
        });
      } catch (error: any) {
        results.push({
          type: "tool_result",
          tool_use_id: call.id,
          content: `Error: ${error?.message ?? error}`,
          is_error: true,
        });
      }
    }
    messages.push({role: "user", content: results});
  }
  return "Sorry, that took too many steps. Please ask in a simpler way.";
}

/**
 * Answers a question in the study assistant chat.
 *
 * The app sends `messages` ([{role, text}], the chat so far ending with
 * the question) and, when asked about a card, `cardId`. Returns `reply`,
 * an exam `proposal` ({name, cardIds}) when one was prepared, and
 * `used`/`limit` for today.
 * @param {CallableRequest} request The request.
 * @return {Promise<object>} The answer.
 */
export async function askStudyAssistantHandler(request: CallableRequest) {
  const {uid, token} = await checkAccess(request);
  const history = cleanHistory(request.data?.messages);
  if (!history.length) {
    throw new HttpsError("invalid-argument", "Write a question first.");
  }
  const cardId = typeof request.data?.cardId === "string" ?
    request.data.cardId : undefined;

  const [cards, packs] = await Promise.all([visibleCards(token), packNames()]);
  const card = cardId ? cards.find((c) => c.id === cardId) : undefined;
  if (cardId && !card) {
    throw new HttpsError("not-found", "That card isn't available.");
  }

  const used = await useOneQuestion(uid);
  const client = new Anthropic({
    apiKey: anthropicApiKey.value(),
    timeout: 240 * 1000,
  });

  const build = (withPictures: boolean) =>
    history.map((m, i): Anthropic.Beta.BetaMessageParam => {
      if (i === 0 && card) {
        return {
          role: "user",
          content: [
            ...cardContext(card, packs, withPictures),
            {type: "text", text: m.text},
          ],
        };
      }
      return {role: m.role, content: m.text};
    });

  try {
    const runner = new AssistantTools(cards, packs, () => progressOf(uid));
    let reply: string;
    try {
      reply = await converse(client, build(true), runner);
    } catch (error) {
      // A card picture Claude couldn't open: ask again without pictures.
      if (card && (card.questionImageUrl || card.answerImageUrl) &&
          error instanceof Anthropic.BadRequestError) {
        logger.warn("Retrying without the card's pictures", {error});
        reply = await converse(client, build(false), runner);
      } else {
        throw error;
      }
    }
    return {
      reply,
      used,
      limit: dailyLimit,
      ...(runner.proposal ? {proposal: runner.proposal} : {}),
    };
  } catch (error: any) {
    await giveBackQuestion(uid);
    if (error instanceof HttpsError) throw error;
    logger.error("askStudyAssistant failed", {error});
    if (error instanceof Anthropic.AuthenticationError) {
      throw new HttpsError(
        "failed-precondition",
        "The AI key isn't set up correctly (ANTHROPIC_API_KEY).",
      );
    }
    if (error instanceof Anthropic.RateLimitError) {
      throw new HttpsError(
        "resource-exhausted",
        "The AI is busy right now. Try again in a minute.",
      );
    }
    if (error instanceof Anthropic.APIError) {
      throw new HttpsError(
        "unavailable",
        `The AI couldn't answer (${error.status ?? "no connection"}). ` +
          "Try again.",
      );
    }
    throw new HttpsError("internal", error?.message || "Internal error");
  }
}

/**
 * Saves the exam the assistant proposed, when the student taps Start.
 * @param {CallableRequest} request Has name and cardIds.
 * @return {Promise<object>} {sessionId, cardCount, isPaid, name}.
 */
export async function createAssistantExamHandler(request: CallableRequest) {
  const {uid, token} = await checkAccess(request);
  const name = cleanSessionName(request.data?.name) ?? "AI exam";
  const wanted = strings(request.data?.cardIds).slice(0, maxSessionSize);
  try {
    const byId = new Map(
      (await visibleCards(token)).map((card) => [card.id, card]),
    );
    const chosen = [...new Set(wanted)]
      .map((id) => byId.get(id))
      .filter((card): card is SearchCard => !!card);
    if (!chosen.length) {
      throw new HttpsError("not-found", "None of these cards are available.");
    }
    const isPaid = chosen.some((card) => card.isPaid);
    const sessionId = await writeToCustomSession(
      uid,
      chosen.map((card) => ({id: card.id, tags: card.tags})),
      isPaid,
      name,
    );
    return {sessionId, cardCount: chosen.length, isPaid, name};
  } catch (error: any) {
    if (error instanceof HttpsError) throw error;
    logger.error("createAssistantExam failed", {error});
    throw new HttpsError("internal", error?.message || "Internal error");
  }
}
