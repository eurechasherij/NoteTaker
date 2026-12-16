// Only the background worker may call the app on 127.0.0.1; a content script on meet.google.com cannot.
chrome.runtime.onMessage.addListener((change) => {
  fetch("http://127.0.0.1:47321/speaker", { method: "POST", body: JSON.stringify(change) }).catch(() => {});
});
