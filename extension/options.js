function show(status) {
  const on = status === "connected";
  document.getElementById("dot").className = "dot" + (on ? " on" : "");
  document.getElementById("status").textContent = on ? "Connected to Wingsuit" : "Not connected";
  document.getElementById("hint").textContent = on ? "" : "Make sure Wingsuit is running. It reconnects by itself within a few seconds.";
}
function refresh() {
  chrome.runtime.sendMessage({ type: "status" }, (r) => show(r && r.status));
}
document.getElementById("reconnect").addEventListener("click", () => {
  chrome.runtime.sendMessage({ type: "reconnect" }, () => setTimeout(refresh, 800));
});
refresh();
setInterval(refresh, 1500);
