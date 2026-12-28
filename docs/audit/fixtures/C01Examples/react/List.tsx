import { useEffect, useState } from "react";

type Card = Readonly<{ id: number; title: string }>;
type Request = Promise<readonly Card[]>;
type Result = { phase: "loading" | "error" | "empty" } | { phase: "success"; cards: readonly Card[] };

export function classify(cards: readonly Card[]): Result {
  return cards.length ? { phase: "success", cards } : { phase: "empty" };
}

export function List({ request }: { request: Request }) {
  const [snapshot, save] = useState<{ request: Request; result: Result }>();
  useEffect(() => {
    let alive = true;
    request.then(
      cards => { if (alive) save({ request, result: classify(cards) }); },
      () => { if (alive) save({ request, result: { phase: "error" } }); }
    );
    return () => { alive = false; };
  }, [request]);

  const state: Result = snapshot?.request === request ? snapshot.result : { phase: "loading" };
  switch (state.phase) {
    case "loading": return <p role="status">Загрузка</p>;
    case "empty": return <p role="status">Нет карточек</p>;
    case "error": return <p role="alert">Ошибка загрузки</p>;
    case "success": return <section>{state.cards.map(card => <article key={card.id}>{card.title}</article>)}</section>;
  }
}
