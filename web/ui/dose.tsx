// The dose help under the entry form: the server's suggestion (/api/entry/preview `dose`) as option
// buttons or, for a meal, the dose slider: one scale from little to much need,
// the recommendation flagged, and where glucose likely ends for the chosen dose (the expected value of the
// normal dose moved by the KF, with the corridor past doses showed around it: dark = every second case,
// line = 8 of 10). The headline uses the dose forecast, which weights the existing net effect for
// corrections. The diary shows the raw effect after saving; the corridor's median offset only shapes the bands (user decision 2026-12-01). The component only draws; app.tsx keeps the choice, fills the insulin field and saves.

import type { ComponentChildren } from "preact";
import type { DoseView, DoseOption as Option, Slider } from "../api.ts";
import type { Num } from "../types.ts";
import css from "./dose.module.css";
import { t, tx } from "./i18n.ts";
import { factorNum, gl, glNum, Icon, num, signedChange, timeOnly, UNIT } from "./lib.tsx";
import { prefs } from "./prefs.ts";

const LAND_AXIS = [40, 280];
const landX = (value: number) =>
  Math.max(0, Math.min(100, ((value - LAND_AXIS[0]) / (LAND_AXIS[1] - LAND_AXIS[0])) * 100));
const landClass = (value: number) => (value < 90 ? css.isLow : value > 160 ? css.isHigh : css.isOk);
const landColor = (value: number) =>
  value < prefs.lowMgdl
    ? "#d9534f"
    : value < 90
      ? "#eb9b8f"
      : value <= 160
        ? "#8fcaa6"
        : value <= 200
          ? "#f2cf86"
          : "#e9b45a";
export const halfUnits = (value: number): number => Math.round(value * 2) / 2;

const doseLabels: Record<string, string> = Object.fromEntries(
  ["split", "normal", "cautious", "carbs"].map(key => [key, t(`dose.variants.${key}`)]),
);

/** The slider's position: a dragged or typed dose (`follow` false: typed, may lie outside), or the "0" button. */
export interface SliderChoice {
  units?: number | null;
  follow?: boolean;
  zero?: boolean;
  /** A split divided by hand: the part for later, kept while the total moves. */
  later?: number | null;
}

/** Where glucose likely ends for `units`: the corridor's five marks with the expected value in the middle. */
// "Wirkt noch" under the dose without the basal drift: the drift has its own line above
// (user request 2026-12-16: the same +45 mg/dL twice read as counted twice). Hidden when
// nothing but the drift acts.
function boardWithoutDrift(board: DoseView["on_board"]): { lowering: number; raising: number } | null {
  if (!board || !(board.lowering_until || board.raising_until)) return null;
  const drift = Number(board.drift_mgdl);
  const lowering = Number(board.lowering_mgdl) - Math.max(-drift, 0);
  const raising = Number(board.raising_mgdl) - Math.max(drift, 0);
  return lowering < 0.5 && raising < 0.5 ? null : { lowering, raising };
}

export function sliderLanding(slider: Slider, units: number): number[] | null {
  if (slider.expected_mgdl == null || slider.isf_mgdl_per_unit == null) return null;
  const center =
    Number(slider.expected_mgdl) + (Number(slider.normal_units) - units) * Number(slider.isf_mgdl_per_unit);
  const land = slider.corridor_mgdl.map((offset: number) => Math.round(center + Number(offset)));
  land[2] = Math.round(center);
  return land;
}

// The slider's dose: the dragged or typed one, else the recommendation. Own IE may lie outside the
// slider: unclamped they show as typed, the thumb stops at the end.
export function sliderUnits(slider: Slider, chosen: SliderChoice | null | undefined, clamp = true): number {
  // The "0" button beside the slider: no insulin, e.g. for a small snack.
  if (chosen?.zero) return 0;
  const lo = Number(slider.min_units),
    hi = Number(slider.max_units);
  const value = chosen?.units ?? Number(slider.recommended_units);
  return clamp || chosen?.follow !== false ? Math.max(lo, Math.min(hi, value)) : value;
}

// With a split the first part is given now: the share of the total, in half units.
export function firstPart(slider: Slider, units: number, later?: number | null): number | null {
  if (later != null && slider.first_percent != null) return Math.max(0, units - later);
  // Calculated fat/protein surcharge: the surcharge comes later, the rest now.
  if (slider.later_units != null) return Math.max(0, units - Number(slider.later_units));
  return slider.first_percent != null ? halfUnits((units * Number(slider.first_percent)) / 100) : null;
}

// The second split part's amount comes from the forecast; the note names the plan and when it fits.
function splitOptionNote(option: Option): string {
  return t("dose.planned", {
    units: num(option.planned_units ?? 0, 1),
    unit: UNIT.insulin,
    time: timeOnly(option.due_at ?? ""),
  });
}

/** Divides a split's total between now and later (user request 2026-12-20: in the form and on the saved entry). */
export function SplitSlider({
  from,
  first,
  later,
  time,
  onLater,
}: {
  /** When a saved entry was injected; the form's first part is now. */
  from?: string;
  first: number;
  later: number;
  time: string;
  onLater: (later: number) => void;
}) {
  const total = first + later;
  return (
    <label class={css.splitBar}>
      <span>
        {from ? t("dose.splitLater", { time: from }) : t("dose.splitFirst")} <b>{num(first, 2)}</b> {UNIT.insulin}
      </span>
      <span>
        {t("dose.splitLater", { time })} <b>{num(later, 2)}</b> {UNIT.insulin}
      </span>
      <input
        type="range"
        min="0"
        max={total}
        step="0.5"
        value={first}
        aria-label={t("dose.splitShare")}
        aria-valuetext={t("dose.splitNow", { first: num(first, 2), rest: num(later, 2), time })}
        onInput={event => onLater(total - Number(event.currentTarget.value))}
      />
    </label>
  );
}

function DoseSlider({
  slider,
  chosen,
  onSlide,
  onZero,
  onLater,
}: {
  slider: Slider;
  chosen: SliderChoice | null | undefined;
  onSlide: (units: number) => void;
  onZero: () => void;
  onLater: (later: number) => void;
}) {
  const lo = Number(slider.min_units),
    hi = Number(slider.max_units),
    rec = Number(slider.recommended_units);
  const pos = (value: number) => (hi > lo ? ((value - lo) / (hi - lo)) * 100 : 50);
  const units = sliderUnits(slider, chosen, false);
  const ends = [lo, hi].map(value => sliderLanding(slider, value));
  const land = sliderLanding(slider, units);
  const first = firstPart(slider, units, chosen?.later);
  const zero = Boolean(chosen?.zero);
  let track: string | null = null;
  if (ends[0]) {
    const stops = [];
    for (let i = 0; i <= 20; i += 1)
      stops.push(`${landColor(sliderLanding(slider, lo + ((hi - lo) * i) / 20)?.[2] ?? 0)} ${i * 5}%`);
    track = `linear-gradient(90deg,${stops.join(",")})`;
  }
  const flagShift = pos(rec) < 15 ? -12 : pos(rec) > 85 ? -88 : -50;
  const span = (from: number, to: number) => ({ left: `${landX(from)}%`, width: `${landX(to) - landX(from)}%` });
  return (
    <div class={css.ds}>
      <div class={css.dsRead}>
        <div class={css.dsDose}>
          <strong>
            {num(units, 1)}
            <small>{UNIT.insulin}</small>
          </strong>
          <span class={css.dsSplit}>{zero ? t("dose.noInsulinShort") : ""}</span>
        </div>
        {land && (
          <div class={css.dsLand}>
            <span>{t("dose.expectedIn4h")}</span>
            <b class={`${css.dsPill} ${landClass(land[2])}`}>
              {glNum(land[2])}
              <small>{UNIT.glucose}</small>
            </b>
            <small class={css.dsIqr}>{t("dose.mostly", { low: glNum(land[1]), high: glNum(land[3]) })}</small>
          </div>
        )}
      </div>
      {land && (
        <div class={css.dsCor} aria-hidden="true">
          <div class={css.dsCorAxis}>
            <div class={css.dsCorLow} style={{ width: `${landX(prefs.lowMgdl)}%` }} />
            <div class={css.dsCorZone} style={span(90, 160)} />
            <div class={css.dsCorW} style={span(land[0], land[4])} />
            <div class={css.dsCorIqr} style={span(land[1], land[3])} />
            <div class={css.dsCorMed} style={{ left: `${landX(land[2])}%` }} />
          </div>
          <div class={css.dsCorScale}>
            {[prefs.lowMgdl, 90, 160, prefs.highMgdl].map(value => (
              <span key={value} style={{ left: `${landX(value)}%` }}>
                {glNum(value)}
              </span>
            ))}
          </div>
        </div>
      )}
      <div class={`${css.dsRail}${zero ? ` ${css.isZero}` : ""}`}>
        <button
          type="button"
          class={css.dsZero}
          aria-pressed={zero}
          aria-label={t("dose.noInsulin")}
          title={t("dose.noInsulinTitle", { unit: UNIT.insulin })}
          onClick={onZero}
        >
          0<small>{UNIT.insulin}</small>
        </button>
        <div class={css.dsSlide}>
          <div class={css.dsFlag} style={{ left: `${pos(rec)}%`, transform: `translateX(${flagShift}%)` }}>
            <b>{t("dose.recommended", { units: num(rec, 1) })}</b>
          </div>
          <i class={css.dsStem} style={{ left: `calc(14px + (100% - 28px) * ${pos(rec) / 100})` }} />
          <input
            type="range"
            class={css.dsRange}
            min={lo}
            max={hi}
            step="0.5"
            value={zero ? Number(slider.recommended_units) : sliderUnits(slider, chosen)}
            aria-label={t("dose.insulinIn", { unit: UNIT.insulin })}
            style={track ? { "--ds-track": track } : undefined}
            onInput={event => onSlide(Number(event.currentTarget.value))}
          />
        </div>
      </div>
      <div class={css.dsEnds}>
        <span>
          {num(lo, 1)} {UNIT.insulin}
          {ends[0] ? ` · ${glNum(ends[0][2])}` : ""}
        </span>
        <span>
          {num(hi, 1)} {UNIT.insulin}
          {ends[1] ? ` · ${glNum(ends[1][2])}` : ""}
        </span>
      </div>
      {!zero && chosen?.follow !== false && first != null && units > 0 && (
        <SplitSlider first={first} later={units - first} time={timeOnly(slider.later_at ?? "")} onLater={onLater} />
      )}
    </div>
  );
}

/** What an option offered before newer data changed it ("vorher X IE"). */
export interface ShownDose {
  units: Num;
  later_units?: Num | null;
}

function DoseOption({
  option,
  before,
  chosen,
  onChoose,
}: {
  option: Option;
  before: ShownDose | undefined;
  chosen: boolean;
  onChoose: (variant: Option["variant"]) => void;
}) {
  const label = doseLabels[option.variant];
  return (
    <button
      type="button"
      class={`${css.doseOption} apply-dose${before ? ` ${css.isChanged}` : ""}`}
      data-variant={option.variant}
      aria-pressed={chosen}
      title={t("dose.optionTitle", { label, units: num(option.units, 2), unit: UNIT.insulin })}
      disabled={!option.savable}
      onClick={() => onChoose(option.variant)}
    >
      <span class={css.doseLabel}>{label}</span>
      <strong>
        {num(option.units, 2)} <small>{UNIT.insulin}</small>
      </strong>
      <span class={css.doseExpected}>
        {option.expected_mgdl != null ? `→ ${gl(option.expected_mgdl, 0)}` : t("dose.noCorrection")}
      </span>
      {option.later_units != null && (
        <span class={css.doseExpected}>
          {t("dose.later", {
            units: num(option.later_units, 1),
            unit: UNIT.insulin,
            time: timeOnly(option.later_at ?? ""),
          })}
        </span>
      )}
      {option.variant === "split" && <span class={css.doseExpected}>{splitOptionNote(option)}</span>}
      {before && (
        <span class={css.doseWas}>
          {t("dose.before", { units: num(before.units, 2), unit: UNIT.insulin })}
          {before.later_units != null && Number(before.later_units) !== Number(option.later_units)
            ? ` + ${num(before.later_units, 1)}`
            : ""}
        </span>
      )}
    </button>
  );
}

// `help` is the preview's dose with options; without it `note` (a message, "wird berechnet", an error) shows.
/** Which factor the carbs are dosed with and where it comes from: the Automatik, or until it has enough meals
 * the breakfast median or Nightscout's I:C (a new user sees why the dose rests on the profile). */
export function factorLine(help: DoseView): string | null {
  if (Number(help.carbs_g) <= 0) return null;
  if (help.auto_units_per_ke != null)
    return t("dose.factorAuto", {
      value: factorNum(help.auto_units_per_ke),
      unit: UNIT.factor,
      count: help.auto_factor_count,
    });
  if (help.units_per_ke == null) return null;
  const breakfast = help.factor_source === "breakfast_day_type";
  return t(breakfast ? "dose.factorBreakfast" : "dose.factorNightscout", {
    value: factorNum(help.units_per_ke),
    unit: UNIT.factor,
    count: breakfast ? (help.breakfast_factor_count ?? 0) : help.auto_factor_count,
    days: help.breakfast_factor_days ?? 0,
    min: help.auto_factor_min_meals,
  });
}

export function DoseHelp({
  help,
  note,
  changed = {},
  choice,
  chosen,
  onChoose,
  onSlide,
  onZero,
  onLater,
}: {
  help: DoseView | null | undefined;
  note?: ComponentChildren;
  changed?: Partial<Record<Option["variant"], ShownDose>>;
  choice: Option["variant"] | null | undefined;
  chosen: SliderChoice | null | undefined;
  onChoose: (variant: Option["variant"]) => void;
  onSlide: (units: number) => void;
  onZero: () => void;
  onLater: (later: number) => void;
}) {
  if (!help) return note || null;
  const withCarbs = Number(help.carbs_g) > 0;
  const splitPart = help.options.find(option => option.variant === "split");
  if (help.slider) changed = {};
  const anyChanged = Object.keys(changed).length > 0;
  const rest = boardWithoutDrift(help.on_board);
  const factor = factorLine(help);
  return (
    <>
      <div class={css.doseHead}>
        <span class={css.doseHeading}>{withCarbs ? t("dose.recommendation") : t("dose.correctionOnly")}</span>
      </div>
      {anyChanged && (
        <p class={css.doseChanged} role="status">
          <Icon name="alert" />{" "}
          {t("dose.changed", { cgm: help.glucose_at ? ` (CGM ${timeOnly(help.glucose_at)})` : "" })}
        </p>
      )}
      {help.glucose_source === "finger" && help.glucose_fresh && (
        <p class={css.doseFactor}>
          {tx("dose.fingerStart", {
            value: <strong>{gl(help.glucose_mgdl, 0)}</strong>,
            time: timeOnly(help.glucose_at ?? ""),
          })}
        </p>
      )}
      {!help.slider && (
        <div class={css.doseOptions}>
          {help.options.map(option => (
            <DoseOption
              key={option.variant}
              option={option}
              before={changed[option.variant]}
              chosen={option.variant === choice}
              onChoose={onChoose}
            />
          ))}
        </div>
      )}
      {help.slider && (
        <DoseSlider slider={help.slider} chosen={chosen} onSlide={onSlide} onZero={onZero} onLater={onLater} />
      )}
      {factor && <p class={css.doseFactor}>{factor}</p>}
      {help.ski_factor && (
        <p class={css.doseFactor}>
          {help.ski_factor.after
            ? t("dose.skiAfter", { scale: num(help.ski_factor.scale, 1) })
            : t("dose.skiDay", { scale: num(help.ski_factor.scale, 1), day: help.ski_factor.day ?? 1 })}
        </p>
      )}
      {help.slider && splitPart && (
        <p class={css.doseFactor}>{t("dose.secondPart", { note: splitOptionNote(splitPart) })}</p>
      )}
      {Number(help.activity_change_mgdl) !== 0 && help.activity_units != null && (
        <p class={css.doseFactor}>
          {t("sport.sport")} <strong>{signedChange(help.activity_change_mgdl, 0)}</strong> ·{" "}
          {(Number(help.activity_units) > 0 ? "+" : "") + num(help.activity_units, 2)} {UNIT.insulin}
        </p>
      )}
      {help.basal_drift && Math.abs(Number(help.basal_drift.mgdl)) >= 1 && (
        <p class={css.doseFactor}>
          {t("dose.basalDrift", { hours: num(help.basal_drift.minutes / 60, 0) })}{" "}
          <strong>{signedChange(help.basal_drift.mgdl, 0)}</strong>
          {!help.correction_rest &&
            help.basal_drift.units != null &&
            ` · ${(Number(help.basal_drift.units) > 0 ? "+" : "") + num(help.basal_drift.units, 2)} ${UNIT.insulin}`}
        </p>
      )}
      {rest && (
        <p class={css.doseFactor}>
          {tx(help.correction_rest ? "dose.rawOnBoard" : "dose.onBoard", {
            value: (
              <strong>
                −{glNum(rest.lowering, 0)} / +{glNum(rest.raising, 0)} {UNIT.glucose}
              </strong>
            ),
          })}
        </p>
      )}
      {help.correction_rest && (
        <p class={css.doseFactor}>
          {t("dose.correctionRest", {
            percent: help.correction_rest.percent,
            value: signedChange(help.correction_rest.applied_mgdl, 0),
          })}
        </p>
      )}
      {help.reason && <p class="hint">{help.reason}</p>}
    </>
  );
}
