import {logger} from "firebase-functions";
import {CallableRequest, HttpsError} from "firebase-functions/v2/https";
import {FieldPath, getFirestore} from "firebase-admin/firestore";
import {checkIfAdminAndThrow} from "../utils/utils";
import {countsAfter, maxBulkCards} from "./bulkUpdateCardTags";
import {CloudStorageService} from "../services/cloudStorageService";

/** Cards created this close together belong to the same import. */
export const importGapMs = 30 * 60 * 1000;

type CreatedCard = {id: string; question: string; createdMs: number};

/**
 * The cards added by the latest import: imported cards (from an Anki
 * file) created close together, starting from the newest.
 * @param {CreatedCard[]} cards Imported cards with when they were created.
 * @param {number} gapMs Longest pause inside one import.
 * @return {CreatedCard[]} The latest import's cards, newest first.
 */
export function latestImport(
  cards: CreatedCard[],
  gapMs = importGapMs,
): CreatedCard[] {
  const sorted = [...cards].sort((a, b) => b.createdMs - a.createdMs);
  const result: CreatedCard[] = [];
  for (const card of sorted) {
    const previous = result[result.length - 1];
    if (previous && previous.createdMs - card.createdMs > gapMs) break;
    result.push(card);
  }
  return result;
}

/**
 * Finds the cards that the last import added to a pack, so the admin can
 * remove them. (Cards an import changed can't be put back: their old text
 * wasn't kept.)
 * @param {CallableRequest} request {packId}.
 * @return {Promise<object>} {ids, count, from, to, examples}.
 */
export async function lastImportedCardsHandler(request: CallableRequest) {
  try {
    checkIfAdminAndThrow(request.auth);
    const packId = request.data?.packId;
    if (typeof packId !== "string" || !packId) {
      throw new HttpsError("invalid-argument", "packId is required.");
    }
    const snapshot = await getFirestore().collection("flashcards")
      .where("packId", "==", packId)
      .select("question", "sourceKey")
      .get();
    const imported: CreatedCard[] = snapshot.docs
      .filter((doc) => String(doc.get("sourceKey") ?? "").startsWith("anki:"))
      .map((doc) => ({
        id: doc.id,
        question: String(doc.get("question") ?? ""),
        createdMs: doc.createTime.toMillis(),
      }));
    const last = latestImport(imported);
    return {
      ids: last.map((c) => c.id),
      count: last.length,
      from: last.length ? last[last.length - 1].createdMs : null,
      to: last.length ? last[0].createdMs : null,
      examples: last.slice(0, 5).map((c) => c.question.slice(0, 200)),
    };
  } catch (error: any) {
    if (error instanceof HttpsError) throw error;
    logger.error("lastImportedCards failed", {error});
    throw new HttpsError("internal", error.message || "Internal error");
  }
}

/**
 * Deletes many cards at once (at most 400): per pack, the cards, their
 * place in the pack and the pack's counts in one transaction; then the
 * students' progress on them, their reports and their pictures.
 * @param {CallableRequest} request {flashcardIds}.
 * @return {Promise<object>} {deleted, missing}.
 */
export async function bulkDeleteCardsHandler(request: CallableRequest) {
  try {
    checkIfAdminAndThrow(request.auth);
    const raw = request.data?.flashcardIds;
    const ids = Array.isArray(raw) ?
      [...new Set(raw.filter((v): v is string =>
        typeof v === "string" && v.length > 0))] :
      [];
    if (ids.length === 0) {
      throw new HttpsError("invalid-argument", "No cards to delete.");
    }
    if (ids.length > maxBulkCards) {
      throw new HttpsError(
        "invalid-argument",
        `At most ${maxBulkCards} cards at a time.`,
      );
    }

    const db = getFirestore();
    const snapshots = await db.getAll(
      ...ids.map((id) => db.collection("flashcards").doc(id)),
    );
    const missing = snapshots.filter((s) => !s.exists).map((s) => s.id);
    const byPack = new Map<string, string[]>();
    for (const snap of snapshots) {
      if (!snap.exists) continue;
      const packId = snap.get("packId") as string;
      byPack.set(packId, [...(byPack.get(packId) ?? []), snap.id]);
    }

    const deleted: string[] = [];
    await Promise.all([...byPack].map(([packId, cardIds]) =>
      db.runTransaction(async (tx) => {
        const packRef = db.collection("packs").doc(packId);
        const idsRef = packRef.collection("flashcard_ids").doc("all_ids");
        const refs = cardIds.map((id) => db.collection("flashcards").doc(id));
        const [pack, packIds, ...cards] = await tx.getAll(
          packRef,
          idsRef,
          ...refs,
        );
        const gone = new Set<string>();
        const changes: {before: string[]; after: string[]}[] = [];
        for (const card of cards) {
          if (!card.exists) continue;
          gone.add(card.id);
          changes.push({before: card.get("tags") ?? [], after: []});
          tx.delete(card.ref);
        }
        if (pack.exists) {
          const counts = countsAfter(pack.get("tagCounts") ?? {}, changes);
          tx.update(packRef, {
            tagCounts: counts,
            tags: Object.keys(counts),
            flashcardsCount: Math.max(
              0,
              (pack.get("flashcardsCount") ?? 0) - gone.size,
            ),
          });
        }
        if (packIds.exists) {
          const list: string[] = packIds.get("flashcardIds") ?? [];
          tx.update(idsRef, {
            flashcardIds: list.filter((id) => !gone.has(id)),
          });
        }
        return [...gone];
      }).then((gone) => deleted.push(...gone))
    ));

    // What else belongs to the deleted cards.
    const writer = db.bulkWriter();
    const chunks: string[][] = [];
    for (let i = 0; i < deleted.length; i += 30) {
      chunks.push(deleted.slice(i, i + 30));
    }
    await Promise.all(chunks.map(async (chunk) => {
      const [progress, reports] = await Promise.all([
        db.collection("fcp_data")
          .where("flashcardId", "in", chunk).select().get(),
        db.collection("flashcard_reports")
          .where(FieldPath.documentId(), "in", chunk).select().get(),
      ]);
      for (const doc of progress.docs) writer.delete(doc.ref);
      for (const doc of reports.docs) {
        await db.recursiveDelete(doc.ref);
      }
    }));
    await writer.close();
    const storage = CloudStorageService.instance;
    await Promise.all(deleted.flatMap((id) => [
      storage.getFlashcardQuestionImageRef(id).delete({ignoreNotFound: true}),
      storage.getFlashcardAnswerImageRef(id).delete({ignoreNotFound: true}),
    ]).map((p) => p.catch(() => undefined)));

    logger.info("Bulk delete", {asked: ids.length, deleted: deleted.length});
    return {deleted, missing};
  } catch (error: any) {
    if (error instanceof HttpsError) throw error;
    logger.error("bulkDeleteCards failed", {error});
    throw new HttpsError("internal", error.message || "Internal error");
  }
}
