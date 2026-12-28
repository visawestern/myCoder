const test = require("node:test");
const assert = require("node:assert/strict");
const { JSDOM } = require("jsdom");
const dom = new JSDOM("<main></main>");
Object.assign(globalThis, {window: dom.window, document: dom.window.document, IS_REACT_ACT_ENVIRONMENT: true});
const { act, createElement } = require("react");
const { createRoot } = require("react-dom/client");
const { classify, List } = require("./dist/List.js");
const cards = [{id: 4, title:"Север"}, {id: 7, title:"Юг"}];

test("classify empty and populated responses", () => {
  assert.deepEqual(classify([]), {phase: "empty"});
  assert.deepEqual(classify(cards), {phase: "success", cards});
});

test("mounted List: loading, cards, reload failure, empty, stale response", async t => {
  const host = document.querySelector("main");
  const root = createRoot(host);
  t.after(async () => { await act(() => root.unmount()); dom.window.close(); });
  const start = async () => {
    const reply = Promise.withResolvers();
    await act(async () => root.render(createElement(List, {request: reply.promise})));
    return reply;
  };
  const view = (titles, status = null, alert = null) => {
    const text = role => host.querySelector('[role="' + role + '"]')?.textContent ?? null;
    assert.deepEqual([...host.querySelectorAll("article")].map(x=>x.textContent), titles);
    assert.equal(text("status"), status);
    assert.equal(text("alert"), alert);
    assert.equal(host.textContent, status ?? alert ?? titles.join(""));
  };
  const first = await start();
  view([], "Загрузка");
  await act(async () => first.resolve(cards));
  view(["Север","Юг"]);
  const retry = await start();
  view([], "Загрузка");
  await act(async () => retry.reject(new Error("fixture")));
  view([], null, "Ошибка загрузки");
  const stale = await start();
  const empty = await start();
  await act(async () => empty.resolve([]));
  view([], "Нет карточек");
  await act(async () => stale.resolve(cards));
  view([], "Нет карточек");
});
