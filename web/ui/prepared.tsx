// Cooking ahead (prototype 2026-12-21, docs/features.md "Cooking ahead"): in "+", the dishes cooked in the last
// week that are not eaten up yet, and "Vorkochen" to estimate a new pot with the meal agent. Picking a dish asks
// how much is on the plate (portions or grams) and fills the entry form with that share; the dose help then
// calculates as always. All amounts come from the server (app/services/prepared.py).

import { useEffect, useState } from "preact/hooks";
import type { PreparedDish, PreparedList, PreparedTaken } from "../api.ts";
import { t } from "./i18n.ts";
import { api, errorText, num, post, toast } from "./lib.tsx";
import css from "./prepared.module.css";

const PORTION_CHIPS = [0.5, 1, 1.5, 2];

function DishRow({
  dish,
  open,
  onOpen,
  onEat,
  onDone,
}: {
  dish: PreparedDish;
  open: boolean;
  onOpen: () => void;
  onEat: (taken: PreparedTaken) => void;
  onDone: () => void;
}) {
  const [portions, setPortions] = useState(1);
  const [grams, setGrams] = useState("");
  const [busy, setBusy] = useState(false);
  const byWeight = dish.weight_g != null && grams.trim() !== "";
  // What the button names before the server scales the pot: the same rounding as prepared.take.
  const carbs = byWeight
    ? Math.round((dish.carbs_g * Number(grams.replace(",", "."))) / (dish.weight_g ?? 1))
    : Math.round((dish.carbs_g * portions) / dish.portions);
  const left =
    dish.weight_g != null && dish.left_g != null
      ? t("prepared.leftGrams", {
          left: num(dish.left_g, 0),
          weight: num(dish.weight_g, 0),
          per100: num(dish.carbs_per_100g, 1),
        })
      : t("prepared.leftPortions", {
          left: num(dish.left_portions, 1),
          portions: num(dish.portions, 1),
          grams: dish.carbs_per_portion_g,
        });

  async function eat() {
    setBusy(true);
    try {
      onEat(
        await post<PreparedTaken>("/api/prepared/take", byWeight ? { id: dish.id, grams } : { id: dish.id, portions }),
      );
    } catch (error) {
      toast(errorText(error), true);
      setBusy(false);
    }
  }

  return (
    <li class={css.dish}>
      <button type="button" class={css.dishHead} aria-expanded={open} onClick={onOpen}>
        {dish.photo && <img src={dish.photo} alt="" />}
        <span>
          <b>{dish.name}</b>
          <small>{left}</small>
        </span>
      </button>
      {open && (
        <div class={css.eat}>
          <div class={css.amounts}>
            <span class="hint">{t("prepared.eatPortions")}</span>
            <span class={css.chips}>
              {PORTION_CHIPS.filter(value => value <= Math.max(dish.left_portions, 0.5)).map(value => (
                <button
                  key={value}
                  type="button"
                  class="chip"
                  aria-pressed={!byWeight && portions === value}
                  onClick={() => {
                    setGrams("");
                    setPortions(value);
                  }}
                >
                  {num(value, 1)}
                </button>
              ))}
            </span>
            {dish.weight_g != null && (
              <label class={css.grams}>
                <span class="hint">{t("prepared.eatGrams")}</span>
                <input
                  type="number"
                  inputMode="numeric"
                  min="1"
                  step="1"
                  value={grams}
                  onInput={event => setGrams(event.currentTarget.value)}
                />
              </label>
            )}
          </div>
          <div class={css.actions}>
            <button type="button" class="primary" disabled={busy || !(carbs > 0)} onClick={eat}>
              {t("prepared.eat", { grams: carbs > 0 ? carbs : "–" })}
            </button>
            <button type="button" class="quiet" disabled={busy} onClick={onDone}>
              {t("prepared.done")}
            </button>
          </div>
        </div>
      )}
    </li>
  );
}

export function PreparedSection({
  onPrepare,
  onEat,
}: {
  onPrepare: () => void;
  onEat: (taken: PreparedTaken) => void;
}) {
  const [dishes, setDishes] = useState<PreparedDish[]>([]);
  const [open, setOpen] = useState<string | null>(null);
  useEffect(() => {
    api<PreparedList>("/api/prepared")
      .then(data => setDishes(data.dishes))
      .catch(() => {
        /* Without the list "+" still works. */
      });
  }, []);

  async function finish(dish: PreparedDish) {
    if (!window.confirm(t("prepared.doneConfirm", { name: dish.name }))) return;
    try {
      setDishes((await post<PreparedList>("/api/prepared/done", { id: dish.id })).dishes);
    } catch (error) {
      toast(errorText(error), true);
    }
  }

  return (
    <section class={css.prepared} aria-label={t("prepared.section")}>
      <div class={css.head}>
        <h3>{t("prepared.section")}</h3>
        <button type="button" class="chip" data-choice="prepare" onClick={onPrepare}>
          {t("prepared.start")}
        </button>
      </div>
      {dishes.length ? (
        <ul class={css.dishes}>
          {dishes.map(dish => (
            <DishRow
              key={dish.id}
              dish={dish}
              open={open === dish.id}
              onOpen={() => setOpen(open === dish.id ? null : dish.id)}
              onEat={onEat}
              onDone={() => finish(dish)}
            />
          ))}
        </ul>
      ) : (
        <p class="hint">{t("prepared.startHint")}</p>
      )}
    </section>
  );
}
