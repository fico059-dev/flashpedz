// functions/src/index.ts
import {initializeApp} from "firebase-admin/app";

// RUN THIS IF YOU GET TYPESRIPT ERRORS WHEN DEPLOYING!!!!!
// ----------------------------------- npm i typescript@latest -------------------------------------------------------

initializeApp();

// IAP
export {verifyPurchase} from "./iap/router";
export {playRtdn} from "./iap/rtdn";

import {onCall} from "firebase-functions/v2/https";
import {addAdminRoleHandler} from "./handlers/addAdminRole";
import {deletePackProgressHandler} from "./handlers/deletePackProgress";
import {renamePackEverywhereHandler} from "./handlers/renamePackEverywhere";
import {deleteFlashcardEverywhereHandler} from "./handlers/deleteFlashcardEverywhere";
import {updateFlashcardEverywhereHandler} from "./handlers/updateFlashcardEverywhere";
import {bulkUpdateCardTagsHandler} from "./handlers/bulkUpdateCardTags";
import {getAppConfigHandler, setAppConfigHandler} from "./handlers/appConfig";
import {listPackCardsHandler} from "./handlers/packCards";
import {
  bulkDeleteCardsHandler,
  lastImportedCardsHandler,
} from "./handlers/importUndo";
import {
  countCustomSessionCardsHandler,
  createCustomSessionHandler,
} from "./handlers/createCustomSession";
import {renameCustomSessionHandler} from "./handlers/renameCustomSession";
import {
  anthropicApiKey,
  askStudyAssistantHandler,
  createAssistantExamHandler,
} from "./handlers/studyAssistant";
import {
  applyTidyHandler,
  checkTidyHandler,
  listTidyHandler,
  previewTidyHandler,
  setTidyStateHandler,
  startTidyHandler,
  tidyOverviewHandler,
  undoTidyHandler,
} from "./handlers/tidyExplanations";
import {
  deleteHighlightHandler,
  listHighlightsHandler,
  saveHighlightHandler,
} from "./handlers/highlights";
import {
  deleteCardSetHandler,
  listCardSetsHandler,
  saveCardSetHandler,
  setCardInSetHandler,
  studyCardSetHandler,
  cardSetCardsHandler,
} from "./handlers/cardSets";
import {
  getStudyLogHandler,
  saveStudyLogHandler,
} from "./handlers/studyLog";
import {uploadCardImageHandler} from "./handlers/cardImages";
import {setProfilePhotoHandler} from "./handlers/profilePhoto";
import {
  getPackAccessHandler,
  listSearchableFlashcardsHandler,
  setPackAccessHandler,
} from "./handlers/packAccess";
import {
  deleteOsceFolderHandler,
  listOsceFoldersHandler,
  saveOsceFolderHandler,
  setOsceFolderHandler,
  setOscePremiumHandler,
  setOsceScenarioImageHandler,
} from "./handlers/osceFolders";
import {getAppAnalyticsHandler} from "./handlers/analytics";
import {devGrantHandler} from "./handlers/devGrant";
import {deletePackEverywhereHandler} from "./handlers/deletePackEverywhere";
import {deletePackWithCardsHandler} from "./handlers/deletePackWithCards";
import {deleteUserAndUserDataHandler} from "./handlers/deleteUserAndData";

export const deleteUserAndUserData = onCall(deleteUserAndUserDataHandler);

// admins
export const addAdminRole = onCall(addAdminRoleHandler);
export const getAppAnalytics = onCall(
  {memory: "1GiB", timeoutSeconds: 300},
  getAppAnalyticsHandler,
);

// pack and pp_data operations
export const deletePackProgress = onCall(deletePackProgressHandler);
export const renamePackEverywhere = onCall(renamePackEverywhereHandler);
export const deletePackEverywhereIfEmpty = onCall(deletePackEverywhereHandler);
export const deletePackWithCards = onCall(
  {timeoutSeconds: 540, memory: "512MiB"},
  deletePackWithCardsHandler,
);

// flashcards operations
export const deleteFlashcardEverywhere = onCall(
  deleteFlashcardEverywhereHandler,
);
// More memory comes with a faster processor (and quicker starts).
export const updateFlashcardEverywhere = onCall(
  {memory: "512MiB"},
  updateFlashcardEverywhereHandler,
);
export const listPackCards = onCall(
  {memory: "1GiB", timeoutSeconds: 120},
  listPackCardsHandler,
);
export const getAppConfig = onCall(getAppConfigHandler);
export const setAppConfig = onCall(setAppConfigHandler);
export const lastImportedCards = onCall(
  {memory: "512MiB", timeoutSeconds: 120},
  lastImportedCardsHandler,
);
export const bulkDeleteCards = onCall(
  {memory: "512MiB", timeoutSeconds: 300},
  bulkDeleteCardsHandler,
);
export const bulkUpdateCardTags = onCall(
  {memory: "512MiB", timeoutSeconds: 300},
  bulkUpdateCardTagsHandler,
);

// AI study assistant (Claude). The key is a Firebase secret.
export const askStudyAssistant = onCall(
  {secrets: [anthropicApiKey], memory: "1GiB", timeoutSeconds: 540},
  askStudyAssistantHandler,
);
export const createAssistantExam = onCall(
  {memory: "1GiB", timeoutSeconds: 120},
  createAssistantExamHandler,
);

// Admin: tidy card explanations with Claude (preview, batch run, review,
// apply, undo).
const tidyOptions = {
  secrets: [anthropicApiKey],
  memory: "1GiB" as const,
  timeoutSeconds: 540,
};
export const tidyOverview = onCall(
  {memory: "1GiB", timeoutSeconds: 120},
  tidyOverviewHandler,
);
export const previewTidy = onCall(tidyOptions, previewTidyHandler);
export const startTidy = onCall(tidyOptions, startTidyHandler);
export const checkTidy = onCall(tidyOptions, checkTidyHandler);
export const listTidy = onCall(listTidyHandler);
export const setTidyState = onCall(setTidyStateHandler);
export const applyTidy = onCall(
  {memory: "1GiB", timeoutSeconds: 540},
  applyTidyHandler,
);
export const undoTidy = onCall(
  {memory: "1GiB", timeoutSeconds: 540},
  undoTidyHandler,
);

// fcp_data operations
// Exams read the tags of every card of the chosen packs: memory (and the
// faster processor that comes with it) like the card search.
export const createCustomSession = onCall(
  {memory: "1GiB", timeoutSeconds: 120},
  createCustomSessionHandler,
);
export const countCustomSessionCards = onCall(
  {memory: "1GiB", timeoutSeconds: 120},
  countCustomSessionCardsHandler,
);
export const renameCustomSession = onCall(renameCustomSessionHandler);
export const saveHighlight = onCall(saveHighlightHandler);
export const deleteHighlight = onCall(deleteHighlightHandler);
export const listHighlights = onCall(listHighlightsHandler);
export const listCardSets = onCall(listCardSetsHandler);
export const saveCardSet = onCall(saveCardSetHandler);
export const deleteCardSet = onCall(deleteCardSetHandler);
export const setCardInSet = onCall(setCardInSetHandler);
export const studyCardSet = onCall(studyCardSetHandler);
export const cardSetCards = onCall(
  {memory: "512MiB", timeoutSeconds: 120},
  cardSetCardsHandler,
);
export const saveStudyLog = onCall(saveStudyLogHandler);
export const getStudyLog = onCall(getStudyLogHandler);
export const setPackAccess = onCall(setPackAccessHandler);
export const uploadCardImage = onCall(uploadCardImageHandler);
export const setProfilePhoto = onCall(setProfilePhotoHandler);
export const getPackAccess = onCall(getPackAccessHandler);
export const listSearchableFlashcards = onCall(
  {memory: "1GiB", timeoutSeconds: 120},
  listSearchableFlashcardsHandler,
);
export const listOsceFolders = onCall(listOsceFoldersHandler);
export const saveOsceFolder = onCall(saveOsceFolderHandler);
export const deleteOsceFolder = onCall(deleteOsceFolderHandler);
export const setOsceFolder = onCall(setOsceFolderHandler);
export const setOscePremium = onCall(setOscePremiumHandler);
export const setOsceScenarioImage = onCall(setOsceScenarioImageHandler);

// subscription operations
export const devGrant = onCall(devGrantHandler);
