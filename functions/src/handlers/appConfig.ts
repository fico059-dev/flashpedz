import {logger} from "firebase-functions";
import {CallableRequest, HttpsError} from "firebase-functions/v2/https";
import {getFirestore} from "firebase-admin/firestore";
import {checkIfAdminAndThrow} from "../utils/utils";

/**
 * The app's settings that admins set and everyone reads: the update
 * notice (app_config/update) and the links to get the app
 * (app_config/links). Served here so they don't depend on database rules.
 */
const configMs = 60 * 1000;
let cached: {at: number; value: object} | undefined;

/**
 * A text value, trimmed and cut to [max] characters; undefined if empty.
 * @param {unknown} value The value sent.
 * @param {number} max Longest allowed.
 * @return {string | undefined} The text.
 */
function text(value: unknown, max: number): string | undefined {
  if (typeof value !== "string") return undefined;
  const trimmed = value.trim();
  return trimmed ? trimmed.slice(0, max) : undefined;
}

/**
 * A web link (https only), or undefined.
 * @param {unknown} value The value sent.
 * @return {string | undefined} The link.
 */
function link(value: unknown): string | undefined {
  const url = text(value, 500);
  return url && /^(https:\/\/|itms-apps:\/\/)/.test(url) ? url : undefined;
}

/**
 * Keeps only what is set.
 * @param {Record<string, unknown>} value The fields.
 * @return {Record<string, unknown>} Without the unset ones.
 */
function defined(value: Record<string, unknown>) {
  return Object.fromEntries(
    Object.entries(value).filter(([, v]) => v !== undefined),
  );
}

/**
 * The update notice to save, from what an admin sent.
 * @param {any} data The notice.
 * @return {Record<string, unknown>} The checked notice.
 */
export function cleanNotice(data: any): Record<string, unknown> {
  const build = Number(data?.build);
  if (!Number.isInteger(build) || build <= 0) {
    throw new HttpsError("invalid-argument", "Enter the build number.");
  }
  return defined({
    version: text(data?.version, 20) ?? "",
    build,
    message: text(data?.message, 1000) ?? "",
    required: data?.required === true,
    iosUrl: link(data?.iosUrl),
    androidUrl: link(data?.androidUrl),
  });
}

/**
 * The links to get the app, from what an admin sent.
 * @param {any} data The links.
 * @return {Record<string, unknown>} The checked links.
 */
export function cleanLinks(data: any): Record<string, unknown> {
  return defined({
    iosUrl: link(data?.iosUrl),
    androidApkUrl: link(data?.androidApkUrl),
  });
}

/**
 * The update notice and the app links. Anyone may read them (signed in
 * or not).
 * @return {Promise<object>} {update, links}.
 */
export async function getAppConfigHandler() {
  try {
    if (cached && Date.now() - cached.at < configMs) return cached.value;
    const db = getFirestore();
    const [update, links] = await db.getAll(
      db.collection("app_config").doc("update"),
      db.collection("app_config").doc("links"),
    );
    const plain = (data: FirebaseFirestore.DocumentData | undefined) => {
      if (!data) return null;
      const copy = {...data};
      delete copy.updatedAt;
      return copy;
    };
    const value = {update: plain(update.data()), links: plain(links.data())};
    cached = {at: Date.now(), value};
    return value;
  } catch (error: any) {
    logger.error("getAppConfig failed", {error});
    throw new HttpsError("internal", error.message || "Internal error");
  }
}

/**
 * Saves the update notice (null turns it off) and/or the app links.
 * Admins only.
 * @param {CallableRequest} request {update?, links?}.
 * @return {Promise<object>} What is saved now.
 */
export async function setAppConfigHandler(request: CallableRequest) {
  try {
    checkIfAdminAndThrow(request.auth);
    const db = getFirestore();
    const now = new Date();
    const data = request.data ?? {};
    if ("update" in data) {
      const ref = db.collection("app_config").doc("update");
      if (data.update === null) {
        await ref.delete();
      } else {
        await ref.set({...cleanNotice(data.update), updatedAt: now});
      }
    }
    if ("links" in data) {
      await db.collection("app_config").doc("links")
        .set({...cleanLinks(data.links), updatedAt: now});
    }
    cached = undefined;
    return await getAppConfigHandler();
  } catch (error: any) {
    if (error instanceof HttpsError) throw error;
    logger.error("setAppConfig failed", {error});
    throw new HttpsError("internal", error.message || "Internal error");
  }
}
