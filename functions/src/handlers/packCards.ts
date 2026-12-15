import {logger} from "firebase-functions";
import {CallableRequest, HttpsError} from "firebase-functions/v2/https";
import {getFirestore} from "firebase-admin/firestore";
import {gzipSync} from "zlib";
import {checkIfAdminAndThrow} from "../utils/utils";

/**
 * A card for the pack editor, with what the app reads (missing fields
 * get their default).
 * @param {string} id The card's id.
 * @param {FirebaseFirestore.DocumentData} data The card.
 * @return {object} The card.
 */
export function editorCard(id: string, data: FirebaseFirestore.DocumentData) {
  const text = (value: unknown) => typeof value === "string" ? value : "";
  const optional = (value: unknown) =>
    typeof value === "string" && value ? value : undefined;
  return Object.fromEntries(Object.entries({
    id,
    packId: text(data.packId),
    question: text(data.question),
    answer: text(data.answer),
    isPaid: data.isPaid === true,
    tags: Array.isArray(data.tags) ?
      data.tags.filter((t: unknown) => typeof t === "string") :
      [],
    questionImageUrl: optional(data.questionImageUrl),
    answerImageUrl: optional(data.answerImageUrl),
    sourceKey: optional(data.sourceKey),
    sourceImages: optional(data.sourceImages),
  }).filter(([, v]) => v !== undefined));
}

/**
 * Every card of a pack for the admin's pack editor, read here (fast, next
 * to the database) and sent as one compressed package, sorted by
 * question. Much quicker on the website than reading the cards one page
 * at a time through the browser.
 * @param {CallableRequest} request {packId}.
 * @return {Promise<object>} {count, gzip}.
 */
export async function listPackCardsHandler(request: CallableRequest) {
  try {
    checkIfAdminAndThrow(request.auth);
    const packId = request.data?.packId;
    if (typeof packId !== "string" || !packId) {
      throw new HttpsError("invalid-argument", "packId is required.");
    }
    const snapshot = await getFirestore().collection("flashcards")
      .where("packId", "==", packId)
      .get();
    const cards = snapshot.docs
      .map((doc) => editorCard(doc.id, doc.data()))
      .sort((a, b) => String(a.question).localeCompare(String(b.question)));
    const json = JSON.stringify(cards);
    logger.info("listPackCards", {packId, cards: cards.length, bytes: json.length});
    return {
      count: cards.length,
      gzip: gzipSync(Buffer.from(json, "utf8"), {level: 6}).toString("base64"),
    };
  } catch (error: any) {
    if (error instanceof HttpsError) throw error;
    logger.error("listPackCards failed", {error});
    throw new HttpsError("internal", error.message || "Internal error");
  }
}
