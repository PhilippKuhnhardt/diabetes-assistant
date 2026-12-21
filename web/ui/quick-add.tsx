// "+" (concept 2026-11-18): a short choice of what to enter, four tiles in a grid; each tile already says what it would do (the correction dose now, whether
// basal is still open today). Choosing hands over to app.tsx, which opens the entry in that mode.

import { useEffect, useState } from "preact/hooks";
import type { PreparedTaken, QuickPick, QuickPicks } from "../api.ts";
import { t } from "./i18n.ts";
import { currentPosition, num, type Position, post } from "./lib.tsx";
import { PreparedSection } from "./prepared.tsx";
import css from "./quick-add.module.css";

// Four tiles: the agent, one full manual entry for carbs and insulin (also a
// correction alone), sport and basal.
export type QuickAddKind = "meal" | "manual" | "exercise" | "basal";

const CHOICES: { key: QuickAddKind; title: string; main?: boolean }[] = [
  { key: "meal", title: `✦ ${t("quick.meal")}`, main: true },
  { key: "manual", title: t("quick.manual") },
  { key: "exercise", title: t("quick.exercise") },
  { key: "basal", title: t("quick.basal") },
];

// The position only picks the place the quick picks are for (as in the entry form); a slow fix does not hold up
// the list for long, then it comes without a place.
const PICKS_POSITION_WAIT_MS = 2500;

function positionSoon(): Promise<Position | null> {
  return Promise.race([
    currentPosition().catch(() => null),
    new Promise<null>(resolve => setTimeout(() => resolve(null), PICKS_POSITION_WAIT_MS)),
  ]);
}

/** Quick picks (user request 2026-12-21): the dishes eaten most at about this time of day and the last ones at
 * this place, chosen by the server (core dishes.rs `quick_picks`). A tap fills "KE & IE" with the dish and its carbs. */
function Picks({ onPick }: { onPick: (pick: QuickPick) => void }) {
  const [data, setData] = useState<QuickPicks | null>(null);
  useEffect(() => {
    let live = true;
    positionSoon()
      .then(position => post<QuickPicks>("/api/dishes/quick", { position }))
      .then(answer => live && setData(answer))
      // Without an answer the four tiles are enough; the list is a shortcut.
      .catch(() => undefined);
    return () => {
      live = false;
    };
  }, []);
  if (!data?.picks.length) return null;
  return (
    <section class={css.picks} aria-label={t("quick.picks")}>
      <p class={css.picksTitle}>
        {data.place?.name ? t("quick.picksAt", { place: data.place.name }) : t("quick.picks")}
      </p>
      <div class={css.pickRow}>
        {data.picks.map(pick => (
          <button
            key={pick.dish_id}
            type="button"
            class={css.pick}
            data-reason={pick.reason}
            onClick={() => onPick(pick)}
          >
            <b class={css.pickName}>{pick.name}</b>
            {pick.carbs_g != null && (
              <small class={css.pickHint}>
                {t(pick.reason === "recent" ? "quick.recent" : "quick.frequent", { grams: num(pick.carbs_g, 0) })}
              </small>
            )}
          </button>
        ))}
      </div>
    </section>
  );
}

export function QuickAdd({
  hints,
  prepared,
  onChoose,
  onPick,
  onClose,
}: {
  hints: Partial<Record<QuickAddKind, string>>;
  // Cooking ahead (web/ui/prepared.tsx), offered while the meal agent is available.
  prepared?: { onPrepare: () => void; onEat: (taken: PreparedTaken) => void };
  onChoose: (kind: QuickAddKind) => void;
  onPick: (pick: QuickPick) => void;
  onClose: () => void;
}) {
  return (
    <div class={css.quickAdd}>
      <div class={css.quickAddHead}>
        <span class={css.grab} aria-hidden="true" />
        <h2>{t("quick.title")}</h2>
        <button type="button" class="quiet" aria-label={t("common.close")} onClick={onClose}>
          ×
        </button>
      </div>
      <div class={css.choices}>
        {CHOICES.map(choice => (
          <button
            key={choice.key}
            type="button"
            class={`${css.choice}${choice.main ? ` ${css.main}` : ""}`}
            data-choice={choice.key}
            onClick={() => onChoose(choice.key)}
          >
            <b>{choice.title}</b>
            <small>{hints[choice.key] || ""}</small>
          </button>
        ))}
      </div>
      <Picks onPick={onPick} />
      {prepared && <PreparedSection onPrepare={prepared.onPrepare} onEat={prepared.onEat} />}
    </div>
  );
}
