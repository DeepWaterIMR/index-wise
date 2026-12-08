# Model selection for a survey index

Step 3 has to leave behind a **defended specification**: formula, family, spatiotemporal
structure, mesh cutoff, barrier. This file is the method. The mechanics are in
`sdmTMBexperiments::sdmTMB_selection()` and friends — see `sdmtmbexperiments.md` for the
catalogue and `?sdmTMB_selection` for the argument reference. **Use the helpers; do not
hand-roll a CV loop.**

A selection table is easy to produce and easy to get wrong. Almost every way it goes wrong is
a comparability failure — two rows that look like they answer the same question but do not.
The rules below exist to stop that, and each is enforced or reported by the helper.

## The comparability contract

1. **Identical records.** AIC and hold-out log-likelihoods only compare models fitted to the
   same response data. If one candidate carries `s(depth)` and another does not, and `depth`
   has gaps, `sdmTMB()` silently drops different rows for each and the AIC column compares two
   different quantities. Build the complete-case frame **once**, up front:

   ```r
   dt_sel <- selection_frame(dt, candidates, extra = c("X", "Y", "year"))
   ```

   `sdmTMB_selection(complete_cases = TRUE)` (the default) does this for you and reports how
   many rows it dropped. Then fit the **selected** specification to the full `dt` — there is no
   reason to keep discarding records because a covariate that did not enter the model is
   missing for them.

2. **AIC is not comparable across different response data.** Same formula, different response
   (biomass vs abundance), or a positive-only Gamma beside a zero-inclusive Tweedie: these have
   no common likelihood scale. Do not put them in one weighted table. `add_aic_weights(group =)`
   exists for the case where you must show them side by side — weights are then computed within
   each group and left blank for singletons. Delta families and Tweedie *on the same response
   column and the same rows* **are** comparable; that is the family-selection stage.

3. **Hold-out log-likelihood per observation, never summed.** A summed hold-out likelihood
   rewards whichever candidate scored the fewest points. `sdmTMB_cv_summary()` divides by
   `n_heldout` and reports `n_heldout` and `folds_pdhess` beside it, so a fragile row is
   visible as such. This is why the plain `sum_loglik` from `sdmTMB::sdmTMB_cv()` (and the
   default metric of `sdmTMB_mesh_cv()`) needs care when candidates differ in size.

4. **Only compare rows marked `comparable`.** It is `TRUE` for a candidate that fitted, whose
   Hessian was positive definite, that saw the modal number of records, and — under CV — every
   fold of which resolved. **Never quote an AIC or NLL difference unless both candidates are
   comparable.** A likelihood from a fit that did not resolve is not evidence.

5. **`sanity()` is reported, not a gate.** `sdmTMB::sanity()` fails routinely on perfectly
   usable fits (`se_magnitude_ok`, `sigmas_ok`), so it does not gate `comparable` — gating on it
   would drop the best-fitting candidate from every comparison. Read it as a reason to consider
   simplifying, and say so in the text when the selected model fails it. A **collapsed smooth**
   is a pass (`sanity_collapsed_smooth()`): when the only failed check is `se_magnitude_ok` and
   an `sd__s()` is below 0.01, the smooth is a straight line and harmless for the index; the
   report's sanity table and text say so. Parameter tables print values outside 0.001–99 999
   in scientific notation, so that the CI of such a parameter stays readable.

6. **Look the winner up in the column, never at row 1.** The table's sort key changes with
   whether CV ran. Use `best_candidate(sel)`; in prose, quote the gap with a value read from
   the table, not typed in by hand.

7. **State the full specification, not a label.** Every row of the table carries a `spec`
   column (formula | family | spatial | spatiotemporal). Print it, or at least the `formula`
   column: a reader cannot tell what "Model 3" was.

## The stages

Each stage is the same operation with a different thing varied, so all of them use
`sdmTMB_selection()` with a different `candidates` list. Every comparison is conditional on the
settings held fixed while it runs, so the order matters: start from the first feasible model of
Step 2, settle each setting in turn, and fix its winner before the next stage varies something
else.

| Stage | Vary | Typical candidates |
|---|---|---|
| 1. Mesh resolution | `cutoff` | A ladder from the Step 2 cutoff down to the finest the machine can afford, e.g. 100, 75, 50, 35, 25 km |
| 2. Random-field structure | `spatial` (per component), `spatiotemporal` | Spatial on/off in each delta component × `ar1`/`rw`/`iid`; two selections when the project has both a SPiCT and a smoothed index (below) |
| 3. Spatial correlation geometry | barrier mesh, `anisotropy` | Isotropic, anisotropic, isotropic with a barrier mesh |
| 4. Fixed effects | `formula` (drop one term, add one) | Full model, each term dropped in turn, candidate additions such as `s(month)` |
| 5. Family re-check | `family` | The Step 3a winner against its runners-up, now with the selected structure |
| 6. Prediction grid | grid cell size | Not a model choice — see *Grid resolution* below |

**Why the mesh comes first.** The mesh fixes the resolution at which every random field can
express spatial structure, and fit time and memory scale with its vertex count, so every later
stage is both conditioned on it and paid for by it. Settling it first on the Step 2
specification keeps the later ladders affordable. If a later stage changes the random-field
structure substantially (spatial fields reinstated, say), re-check the mesh once at the end.

**Why the random fields come before the formula.** Whether a spatial field is estimable, and
whether an AR1 field has absorbed the persistent spatial pattern (correlation at or near 1), are
properties of the field structure on a given mesh. A fixed effect such as `s(depth)` competes
with the spatial field for the same signal, so ranking fixed effects under a field structure
that will later change ranks them against the wrong alternative.

Earlier versions of this file ranked components and fixed effects first and the mesh last. That
order is still valid when the Step 2 mesh is already close to final. When the Step 2 mesh is a
deliberately coarse smoke-test mesh it is not, because the mesh decision would re-open every
comparison made on it.

Stage 2 has an assessment constraint, not just a statistical one — see the section below.

## Mesh resolution: the fastest mesh within tolerance of the best

A finer mesh is not a better model by default. It is a larger one: more random-field vertices
per time step, longer fits (time grows roughly with the square of the vertex count), more
memory, and more chances for a variance parameter to collapse. What matters is whether a finer
mesh predicts unsampled places and years better, and whether it changes **the index the
assessment will read**, above all its terminal years.

Select the cutoff by **prediction, the index and cost together**. The reference is the cutoff
with the best space–time block ELPD among those that pass every `sanity()` check. Then take
the **fastest cutoff that passes `sanity()` and whose index stays within $\tau = 5$ % of the
reference index** (terminal year, five-year mean Δρ and MARD, level included), with every cutoff
between it and the reference within $\tau$ too. With many thousands of hauls an ELPD
difference can be several SEs and still not move the index, so the practical test for this
computational setting is the index of the best-predicting model, not the one-SE rule (tusk ICES
1–2, 2026: 15 km best, 20 km 4.5 SE lower but within 4.5 % of its index at less than half the
fit time, so 20 km; ling: 30 km best and 40 km 7 % away, so 30 km). With random-haul folds, held-out log-likelihood keeps improving as the mesh is
refined, because a finer field fits local, station-scale structure that neighbouring training
hauls share with the held-out ones; that would push the mesh towards the finest one tested. Block
folds remove those neighbours, and the finer meshes then often predict
*worse* (ling ICES 1–2, 2026: 30 km best, 20 and 15 km more than two SEs below it). If only
random folds are available, use the index-stability rule below as the primary criterion.

Always report the stability of the index as a check, in the spirit of Mohn's rho (Mohn
1999): treat each coarser mesh as a perturbation of a fine reference mesh and ask how far it
moves the end of the series. 
1. **Fit a ladder** of cutoffs from coarse to as fine as is affordable (e.g. 100, 75, 50, 35,
   25 km), with everything else at the Step 2 settings. Predict each fit on the same grid at the
   same reference and compute the index without bias correction.
2. **Take the finest mesh as the reference** and, for every cutoff, compute the relative
   difference of the annual index from it, $r_t = I_{c,t} / I_{\mathrm{ref},t} - 1$, and three
   summaries:
   - the **terminal-year difference** $r_T$;
   - the **mesh $\Delta\rho$**, the mean of $r_t$ over the last $n$ years ($n = 5$, the usual
     retrospective window) — Mohn's rho with mesh coarsening in place of data peeling;
   - the **mean absolute relative difference** over the whole series, which guards against a
     mesh that matches the end of the series but distorts its trend.
3. **Check the ladder:** if the differences shrink steadily towards the reference but the
   second-finest mesh is still outside the tolerance, the reference is not yet a reference;
   extend the ladder before choosing. If they scatter without a trend, the ladder is adequate.
4. **Choose the coarsest cutoff whose three summaries are all within the tolerance** $\tau$.
   Also report whether every finer cutoff is within it (the index has *stabilised*). Do not
   require stabilisation: the differences often scatter non-monotonically around the reference
   by a fraction of the index standard error (Atlantic halibut N62: 50 km within 1 %, 35 km at
   5.8 %), and requiring it would force the most expensive mesh. When the differences scatter,
   say so and read them as noise around the reference rather than a converging sequence.
   The default is $\tau = 0.05$: an order of magnitude below the Mohn's rho values usually
   regarded as acceptable for an assessment (about −0.15 to 0.20 for longer-lived species;
   Hurtado-Ferro et al. 2015) and well inside the coefficient of variation of a typical survey
   index. Use a smaller tolerance if the index CV is small.

Report vertex count, fit time and fitted-object size beside the three summaries, and show the
selection as one four-panel figure (`plot_mesh_selection()` in the template's `<stock>-5-validate.qmd`):
(a) ΔELPD ± one paired SE; (b) the mesh $\Delta\rho$ and the
terminal-year difference against the cutoff, with the tolerance band; (c) fit time labelled with
the vertex count; (d) the index under every cutoff. The selected mesh is where (b) enters the
band, read against the cost in (c). Report the cross-validated
ELPD as well, as supporting information — a cutoff that is much worse on ELPD *and* moves the
index is clearly too coarse — but do not select on it.

After the other stages are settled, confirm once that the selected cutoff still meets the
tolerance against the reference under the final structure, since a reinstated spatial field or
a different formula can change how sensitive the index is to the mesh.

## Spatial correlation geometry: barrier and anisotropy

Coastlines and fjords make Euclidean correlation wrong near land. A barrier mesh
(`sdmTMBextra::add_barrier_mesh()`) stops correlation crossing land; an anisotropic field
(`anisotropy = TRUE`) lets correlation run further along the coast than across it. Both matter
most where a narrow, coast-parallel distribution meets a ragged coastline, and least where the
area they influence (fjords, sounds) is small compared with the open shelf the index integrates.

Treat both as **sensitivity checks on the selected mesh**, not as ranking candidates: fit the
selected specification with and without each, and compare the indices and the per-cell
predictions with `compare_models()`. Adopt one only if it changes the index or is clearly
preferred on the selection metric. sdmTMB does not combine a barrier mesh with anisotropy, so
the comparison is three models (isotropic, anisotropic, barrier), not a 2 × 2.

## Fixed effects: design terms need care

- **Survey and gear are usually not crossable.** Most survey series fish one standard gear, so
  `cruiseseries * geartype` is not estimable, and even the additive model identifies the gear
  effect only from the series that used both gears. Check the series × gear cross-table in the
  data report before fitting anything. A series with a handful of hauls of the other gear is
  more likely a recording error than a design feature, and must be flagged there.
- **Drop a design term the data do not need.** If removing the series term does not worsen the
  selection metric, drop it: one factor fewer is one reference level fewer to defend.
- **Choose the prediction reference explicitly** (series, gear, month, catchability covariates).
  It sets the index level, not its shape, but it must be a level with good coverage in the data.
  Put the reference month where the main survey samples the bulk of the stock, not at the most
  sampled month: a month dominated by one series ties the whole index level to that series
  (`index-level-and-trend.md`).
- **Cruise series and trawl model as candidates.** When the survey mix changes over the years
  (a series ends, another starts), an unmodelled catchability difference between series bends
  the trend. Test a cruise-series factor (`fsurvey`, predicted for `REFERENCE_SURVEY`) in this
  stage; where trawl models differ within a gear type, a trawl-model group factor (`fgear`) in
  place of the gear type. Read the confounding table (series × month, gear, depth) first: a
  series factor and a month factor are partly the same term when each series fishes in its own
  months.
- **Check balance over time, not only the series × gear cross-table.** A gear or survey whose
  share of hauls swings between years is confounded with the year effect: its catchability is
  estimated from a few years and the shift can be read as a trend. The data report's
  `design_balance()` tables flag such levels; decide before fitting whether to drop, model or
  accept them.
- **Catchability covariates** (time of day, sun altitude; `CATCHABILITY_TERMS`) are candidates
  in this stage like any other term. Add them where the species is known to migrate vertically,
  keep them only if they earn their place, and predict at the configured reference.
- **Depth limits.** Limit the prediction grid at a depth comfortably beyond the deepest positive
  catch. If the depth smooth falls to negligible density before that limit, the limit does not
  affect the index; check this rather than assume it.
- **Missing years in an AR1 or RW series.** A year with no survey breaks the time steps. Pass
  the gap to `sdmTMB(extra_time = ...)` so the process stays evenly spaced; sdmTMB prints the
  vector it wants.

## Simpler models converge more often

Every index product (total, length groups, the assessment index) must converge with the same
structure. A specification that only just converges for total biomass will often fail for a
sparser length group. When two candidates are not distinguishable on the selection metric,
prefer the simpler one, and confirm that the chosen structure converges for every product before
calling the selection final.

"Not distinguishable" needs a rule, stated before the results are seen. Use the
**one-standard-error rule** (Hastie et al. 2009, §7.10): among the *eligible* candidates
(converged, comparable, passing `sanity()`), choose the one with the fewest parameters whose
cross-validated ELPD is within one **paired** standard error of the best. The paired SE comes
from the per-observation differences on one shared fold assignment, which is far smaller than
the SE of either ELPD alone. Apply the same rule to every model-structure stage (random-field
components, family, fixed effects), the formula stage included — an exception for "best ELPD"
there quietly re-admits the larger model. The computational stages, mesh and prediction grid,
use the index tolerance $\tau$ instead (see *Mesh resolution* above).

- **Separate selection sets.** When one stage serves two products — the IID + year structure
  for a SPiCT index and the AR1/RW structure without a year factor for a smoothed index — run
  the rule twice, each set against its own best. A smoothed structure that predicts better
  does not replace the SPiCT structure (the assessment constraint), and the smoothed index
  still gets a selected structure. Among smoothed candidates, fewer parameters: a random walk is
  an AR1 field with the correlation fixed at one, and a model without the spatial field is
  simpler than one with it. Later stages run on the SPiCT model; the smoothed index takes their
  fixed effects, geometry and family with its own field structure.
- **Families have a complexity order too.** Tweedie is the simplest (one linear predictor and
  one set of fields); the delta families have two, and all have the same number of parameters
  (the Poisson link adds none). Rule: Tweedie if within one SE of the best; otherwise the
  best. Parsimony cannot choose among equally complex delta families, so there is no "keep the
  incoming family" tie-break (ling/tusk decision, 2026-11-26). Cross-validate every family, so
  the simplest is never left out of the comparison by an AIC shortlist.
- **Report the difference from the best, not from the incoming model.** Give each
  cross-validated candidate's ΔELPD from the best candidate of its set and the paired SE of
  *that* difference: the rule is then readable in one row (within one SE when −ΔELPD ≤ SE).
  A ΔELPD from the incoming model with its SE cannot be used to check the rule, because the SE
  of the difference from the best is a different number; a Δ/SE column adds nothing once the
  difference is from the best.
- **The SPiCT structure has IID spatiotemporal fields in both delta components**
  (`is_assessment_spec()`). The year factor scales every cell alike, so a component without a
  spatiotemporal field keeps the same spatial pattern in every year: the index cannot show a
  change in distribution, and regional indices are forced to follow the total (lotidae ling and
  tusk: r = 1.00 in every area with a one-component field). The one-component IID variants are
  cross-validated and reported (set Other) but not selectable (lotidae decision 2026-11-27).
- **Shortlist for the field stage.** Cross-validate the base model, every converged
  IID-in-both-components candidate, the best few IID + year candidates by AIC, and every smoothed candidate when a smoothed index is also delivered;
  AR1/RW structures cannot become the SPiCT structure, so for that selection they are reported
  only. AR1 + year sits with the smoothed candidates for comparison but cannot be the smoothed
  index (no year factor). Also cross-validate the model without spatiotemporal fields, compared
  with the best IID + year candidate, to show what the fields add. A run can skip the
  cross-validation of listed candidates with `selection/cv-exclude.txt` (one name per line;
  the incoming model is always cross-validated).
- **Every component needs a temporal term.** The index changes between years only through the
  year factor and the spatiotemporal fields. A delta component with neither is constant over
  the years and flattens the index (the ling fishable index with IID fields in the positive
  component only and no year factor, 2026-11-26). The stage runner drops such candidates and
  the report stops on them (`check_temporal_terms()`); a model fitted without the year factor
  takes the field structure of the smoothed index (`report_no_year_spec()`).
- **Tweedie often fails.** In ling/tusk ICES 1–2 (2026) Tweedie gave no fit or no
  positive-definite Hessian for either species, so it was never cross-validated. Say so in the
  family table; do not let its absence read as a comparison it lost.
- **A missing fit is not a non-convergence.** If a candidate left no fit object (the process
  crashed), mark it as such in the table and rerun it; do not report it as "converged: FALSE".
  Keep the server logs of failed candidates until the stage is rerun.

## Confirm the final specification one setting at a time

The staged search above carries each winner forward, so later stages are conditional on earlier
choices. Once a specification is in `config.yaml`, confirm it **one setting at a time**: for each
stage, vary that setting alone around the final model and hold every other setting at its final
value. If any stage's selection differs from the final model, report it as an inconsistency,
update `config.yaml`, and re-render until every comparison agrees with the model being carried.
This makes each table a direct check on the reported model rather than on an intermediate one.

## Selection criteria versus diagnostics of the final model

Select on predictive skill (cross-validated ELPD, with AIC as a first filter), convergence and
`sanity()`, and the effect on the index. The following are **diagnostics of the final model**,
not criteria for choosing between candidates:

- **Simulation-based residuals** (DHARMa). Slow to compute and, across candidates of one family,
  usually alike. Compute them for the final model only, behind a toggle, and cache the residual
  object so a re-render does not recompute it.
- **Retrospective patterns** (`sdmTMB_retro()`, Mohn's rho). A specification must not be tuned to
  make the retrospective look good.
- **Confidence-interval width.** Narrower intervals look like a better model, but the interval is
  only as good as the model behind it, and for these models it is not always trustworthy. Use it
  to describe the final index, not to choose it.
- **Agreement with an existing assessment index.** A plausibility check on shape; reproducing the
  old index is not the goal. The final report's bridging section (`bridging-section.qmd`)
  rescales both series to their overlap mean and flags years that moved more than
  `REVISION_TOLERANCE` (default 20 %); every flagged year needs an explanation (new data, late
  components, filters, family, domain), not a model change.
- **Robustness to the data** (`robustness-section.qmd`): whole-station subsampling within years,
  start-year peels, the terminal year without components that usually arrive late
  (`LATE_COMPONENTS`), and down-weighting a year with a known problem. Subsample stations, not
  rows: in a stacked class model a row is one class at one station. Down-weighting is a
  sensitivity with a recorded reason, never a way to tune the index.

## Comparing candidates fitted to different response scales

AIC and held-out log-likelihoods are only comparable between models of the **same response
variable** (comparability rule 2). A survey-index project often wants to compare across exactly
that boundary: a density response $\rho_i = B_i / A_i$ (catch per swept area) against raw catch
$B_i$ with a $\log A_i$ offset. As sdmTMB reports them the two are on different likelihood
scales, but the change-of-variable (Jacobian) correction puts them on one. Since
$\mathrm{d}B / \mathrm{d}\rho = A$,

$$\log f_\rho(\rho_i) = \log f_B(B_i) + \log A_i ,$$

and the correction applies **only to observations with a positive catch**. A zero contributes a
probability mass, $P(B_i = 0) = P(\rho_i = 0)$, which does not change under the transform. So, for
delta and Tweedie families alike,

$$\ell_\rho = \ell_B + \sum_{i:\, B_i > 0} \log A_i .$$

Apply it to the in-sample log-likelihood (and hence AIC) and, per held-out observation, to the
cross-validated log predictive density:

```r
# Add to a catch-scale log-likelihood to express it on the density scale.
jacobian_to_density <- function(log_area, positive) sum(log_area[positive])
# Per-observation version for cross-validated pointwise log-likelihoods.
jacobian_obs <- function(log_area, positive) ifelse(positive, log_area, 0)
```

Report raw and corrected columns side by side so the size of the artefact is visible. Uncorrected,
the catch-scale model gains $-2\sum \log A_i$ AIC units for nothing; with swept areas of a few
hundredths of a square nautical mile and a thousand positive hauls that is thousands of units,
enough to swamp any real difference.

Two checks make the correction trustworthy:

1. A standard delta-lognormal or delta-gamma fitted to $\rho$ without an offset and to $B$ with a
   $\log A$ offset is **the same model**: identical estimates, identical index, log-likelihoods
   differing by exactly $\sum_{B_i > 0} \log A_i$. Verify this once on the project's data.
2. Where all candidates can be fitted to the **same** response, do that instead. With an offset,
   a standard delta model on $B$ is the density model, so a family comparison fitted entirely on
   the catch scale needs no correction at all.

`sdmTMB_selection()` does not apply this correction; compute it from the table and the stored
fits.

## Prefer a Poisson-link delta family when swept area varies

In a standard delta family the sdmTMB `offset` enters the **positive component only**, so the
swept area cannot affect the probability of a zero catch: a short and a long haul at the same
place have the same modelled encounter probability. A Poisson-link delta model
(`delta_lognormal(type = "poisson-link")`, `delta_gamma(type = "poisson-link")`; Thorson 2018)
removes that limitation. Its first linear predictor is log group density, the offset enters it as
$n_i = \exp(\log A_i + \eta_{1i})$, the encounter probability is $p_i = 1 - \exp(-n_i)$, and the
expected catch is $\exp(\log A_i + \eta_{1i} + \eta_{2i})$, so effort drives both components. It
takes continuous catch weight; counts are not needed.

**Prefer the Poisson-link family when it fits at least as well as the alternatives** (corrected
cross-validated ELPD, then corrected AIC) **and converges with the structure every product
needs.** The reason is structural, not only statistical: it is the only delta parameterisation in
which the effort model is coherent for the zeros. Its extra structure makes convergence the
binding constraint, so it is not preferred if it fails `sanity()` where a standard delta passes.

**The report fits the offset version of a selected Poisson-link family** (`REPORT_EFFORT: auto`,
`report_effort()`). The selection compares all candidates on the response of `EFFORT` (by
default the swept-area density), where the families are comparable. When a Poisson-link family
wins, the report models the catch with the log swept-area offset, so that swept area also enters
the encounter probability; with a logit link the two versions are the same model, so nothing
changes. The `offset` sensitivity then refits the density model of the selection, and the
report, validate and sensitivity texts say which response was used (lotidae, 2026-11-27).

**The family stage compares both responses** (EFFORT: density). The Poisson-link families are
also fitted as catch + log swept-area offset (`stage_candidates()`, `run_candidate()`). Their
log-likelihoods move to the density scale with the Jacobian: `cv_loglik + log A` for every haul
with catch, `AIC − 2 Σ log A` (`read_stage(offset_names =)`); empty hauls need no correction.
The identity is exact for a logit-link delta family (config/test-index-helpers.R). The selected
response is written to `FINAL_MODEL$EFFORT` by `sync_final_model.R` and followed by
`report_effort()`; without it (older selections), the Poisson-link rule above applies.

**CV scores carry Monte Carlo noise.** `sdmTMB_cv()` (sdmTMB ≥ 1.2) scores held-out hauls with
`predictive = "mle-mvn"` (`nsim = 100`) by default, so the same candidate cross-validated twice
gives per-haul log-likelihoods up to ~0.5 apart and sums a few units apart (pcod test,
2026-11-27). `sdmTMB_selection()` does not set a seed or `predictive`. Treat ELPD differences of
a few units as ties, and read `cv_loglik_mle_eb` (deterministic) when two candidates are close.

**Tweedie with an offset is coherent too.** It has one linear predictor, so the offset scales
the mean $\mu_i = \exp(\log A_i + \eta_i)$, and the probability of a zero,
$P(Y_i = 0) = \exp\{-\mu_i^{2-p} / [\phi(2-p)]\}$, falls as swept area grows. It is therefore a
valid baseline beside the Poisson-link delta families, and it is the family of many existing
survey indices. **When a new index replaces an existing one, include the existing index's
family among the candidates**, so the bridging comparison (Step 4) can separate a change of
family from a change of data or domain. Tweedie's single linear predictor is also its limit:
covariates cannot act differently on occurrence and on positive catch.

Practical notes:

- **Predict at `offset = 0`** (one unit of swept area) so the prediction is a density and
  `get_index(area =)` scales it once. The encounter/positive split reported at that point is not
  interpretable — one square nautical mile is tens of times a typical haul, so $p$ saturates —
  only the product is.
- **The random-field structure may need to change with the family.** Under a Poisson-link the
  components mean different things (log group density and weight per group), and a spatial field
  that was estimable in one component of a standard delta model may collapse in the other. Re-run
  the random-field stage after changing family rather than carrying the old structure across.
- **It is a candidate to test, not a default.** In one benchmark (total biomass, same data and
  response, so AIC comparable) the Poisson-link delta-lognormal converged and passed `sanity()`
  but was 502 AIC units worse than the standard delta-lognormal; the indices differed little
  (median ratio 0.98, within ±9 % in the well-sampled years, larger in sparse early years), and
  the fit took about 20 % longer. Report such a result and keep the better-fitting family.
- When combining delta components in prediction code, use `est1 + est2` for the Poisson link
  and `plogis(est1) * exp(est2)` for a logit first component. `plogis()` on a Poisson-link
  `est1` gives a plausible-looking but meaningless map.

## Grid resolution

The prediction grid does not change the fit, but it changes the index (through how well the cells
follow the coastline and the depth limit) and it dominates the cost of prediction: the predicted
object grows with cells × years, and `get_index()` with bias correction is the step that runs out
of memory. Choose the grid by the mesh's stability rule with a **stricter tolerance,
$\tau = 1$ %**: the fastest grid whose terminal-year difference, five-year mean difference and
MARD from the finest grid are all within $\tau$. Compute the differences on the index itself,
level included: the model is the same and only the summation changes, so the finest grid is the
correct sum, up to the resolution of the depth data. The mesh tolerance (5 %) allows for the
reference mesh being itself an uncertain estimate; the grid reference is known, and a finer
grid costs only computing time and memory, so 1 % is affordable. Judge each grid on its own,
without requiring every finer grid to pass: grid differences are not monotone in cell size,
because they depend on where cell centres fall relative to steep slopes (ling and tusk,
ICES 1–2, 2026: tusk 10 km MARD 1.3 %, 20 km 0.2 %). Predict the selected model on a ladder of
cell sizes (e.g. 5, 10, 20, 30, 50, 100, 200 km; the very coarse ones show where the index
starts to move) and record the index time and grid size. A grid finer than the rule needs is a
legitimate choice, e.g. one grid for several species. A grid much finer than the mesh can
resolve adds cells, not information; a grid much coarser than the mesh cutoff starts to
misrepresent the domain boundary.

**Every stage gets three outputs**: the table, `plot(sel)` (the status-coded ranking), and
`plot(sel, type = "index", newdata = grid)`. The third is the one that matters most and is the
one most often skipped: *does this choice actually move the index?* A stage where the winner
and the runner-up produce the same index is a stage you can stop arguing about.

## Cost control: AIC first, CV on a shortlist

A cross-validated candidate costs `k` fits. Cross-validating a ten-candidate ladder at `k = 10`
is a hundred spatiotemporal fits, which is days, not hours. Rank on AIC first, then
cross-validate the top few:

```r
sel <- sdmTMB_selection(cands, data = dt_sel, ..., cache_dir = sel_dir,
                        cache_prefix = "fixed")                # cheap: 1 fit each
short <- best_candidate(sel, n = 3, by = "aic")
cv <- sdmTMB_selection(cands[short], data = dt_sel, ..., cv = 10, cache_dir = sel_dir,
                       cache_prefix = "fixed")                 # reuses those fits
```

Keep the same `cache_prefix` for the two calls. The cache holds the whole-frame fit and the
cross-validation in separate files per candidate, so the second call reuses the fits the ladder
already paid for and pays only for the folds.

The shortlist is defined by AIC rank and nothing else — no candidate is designated in advance
and none is exempt — so if the ladder is re-run with different covariates the shortlist follows
the evidence. Candidates far down the AIC table are not rescued by predictive performance, and
spending a day establishing that changes nothing.

## Which cross-validation asks which question

**Default: space–time block folds.** The template builds them with `load_cv_folds()`
(`R/report_helpers.R`) and passes them as `fold_ids`. The region is divided into squares; every
square–year combination is a group, assigned largest first to the fold with the fewest hauls so
far. A fold holds out an area in some years while the same area stays in the training data in
other years — exactly what the index does when it predicts a grid cell that was not sampled in a
given year.

- **Block size by nearest-neighbour distance matching (kNNDM; Milà et al. 2022; Linnenbrink et
  al. 2024).** The score measures the prediction error of the index only if the held-out hauls
  are about as far from the training hauls as the grid cells are from the hauls. Blocks that are
  too small leave training hauls right next to the held-out ones (optimistic, like random folds;
  Roberts et al. 2017); blocks that are too large test long extrapolations the index seldom
  makes (pessimistic when the hauls cover the region; Wadoux et al. 2021). For each candidate
  size (10–400 km) `block_size_distances()` makes the folds and compares the distance from each
  held-out haul to the nearest training haul *of the same year* with the distance from each grid
  cell to the nearest haul of the same year; the mismatch is the Wasserstein-1 distance (mean
  absolute difference of quantiles, km). The curve is typically flat over small and intermediate
  sizes and rises steeply for large ones: small blocks match the bulk of the grid cells (close
  to a haul) but miss the tail of cells far from any haul in poorly sampled years, larger blocks
  reach the tail but move the bulk. **Use the largest block size of the flat part**
  (`knndm_block_size()`: from the lowest mismatch, larger sizes while within `SELECTION:
  BLOCK_TOL`, default 10 %, of the lowest). This follows parsimony: among sizes that match about
  equally well, the largest is the strictest test of prediction away from the training hauls,
  so a more complex model wins only if it predicts better even with the least local
  information. `CV_BLOCK_KM` in `config.yaml` overrides it (e.g. one size for two species of a
  project: the smaller of their flat-part maxima). The validate document shows the distance
  distributions, the mismatch curve and a schematic (`docs/assets/cv-block-schematic.svg`).
  Ling/tusk ICES 1–2 (2026): grid cells median 19–23 km and 90 % within 100–120 km of a haul;
  mismatch flat 10–150 km (ling) and 10–100 km (tusk), steep above 200 km; 100 km used for both.
  The earlier rule, **blocks as wide as the Matérn range** (`matern_range()`, 300–400 km there),
  gave held-out hauls a median 85–95 km from the training data, a mismatch 2–2.6 times the
  flat-part level: the range says how far the fields stay correlated, not how far the index
  predicts. With 100 km instead of range-sized blocks and the same candidates, the
  mesh, field, geometry and fixed-effect decisions of ling stayed the same; the family pick
  swapped between two delta families less than half an SE apart.
- **Usability check.** Every fold fit of the base model must converge with a positive-definite
  Hessian. If not, the folds (or the model) need changing before any comparison means anything.
- **Make the folds once and save them** (`cv-folds.rds`), so every stage scores the same hauls
  and paired differences are valid. Re-make them (and rerun every stage) when the model data
  change — a filter, a dropped nation, a new year — or when the prediction grid or the hauls
  change the block size; never compare CV results across two fold sets.

Alternatives, for special questions only:

- **Random folds** (`cv = k` without `fold_ids`) hold out scattered stations: this measures
  *interpolation* over short distances and favours models that overfit local structure. Do not
  use it for selecting index models.
- **Spatial blocks across all years** (`blockCV::cv_spatial()`) hold out whole areas in every
  year: *extrapolation* into ground never sampled, harsher than what the index does.
- **Leave-future-out** (`lfo = TRUE`) fits to years up to *t* and scores year *t + 1*: the
  question an assessment update asks, hardest for an AR1 field whose terminal year ends the chain.

### ELPD in one paragraph (for reports)

For each haul, `cv_loglik` is the log density of the observed response under the model fitted
without that haul's fold; their sum is the expected log pointwise predictive density (ELPD;
Vehtari et al. 2017) — the negative of an out-of-sample negative log-likelihood, higher is better.
In-sample likelihood always improves with flexibility, and AIC penalises only fixed parameters,
while most of the flexibility of these models sits in random fields (thousands of random effects,
one or two hyperparameters), so AIC under-penalises richer field structures and is not comparable
across meshes. Compare candidates by the paired difference over the same hauls,
ΔELPD = Σ dᵢ, with the SE of the difference itself (`cv_paired()`). Hauls of one square × year
group are held out together, so their differences are not independent: compute the SE from the
group sums, $\mathrm{SE} = \sqrt{G}\,\mathrm{sd}(D_g)$ with $D_g = \sum_{i \in g} d_i$ over the
$G$ groups, not from single hauls (√n · sd(dᵢ)). The block-level SE was 0–60 % larger than the
haul-level one in ling/tusk ICES 1–2 (2026) and changed no decision, but the haul-level SE
overstates the evidence. Select
with the one-standard-error rule in every stage (Breiman et al. 1984; Hastie et al. 2009; Yates
et al. 2023): the simplest candidate within one SE of the best, or the incoming one where the
candidates are not ordered by complexity (families). One rule for all stages keeps the
decisions comparable; a two-SE threshold is more conservative but has no stronger basis. Report
ΔELPD, SE(Δ) and Δ/SE in the stage tables, a column marking the candidates within one SE of the
best, and the MARD of each candidate's mean-scaled index from the incoming model's. Delta-lognormal, delta-gamma and Tweedie candidates are comparable on
ELPD because they predict the same observed response. Put a short version of this paragraph in
every validate document's methods: readers are rarely familiar with ELPD.

### Stage vocabulary

Each stage starts from an **incoming model** (the model selected at the previous stage) and ends
with a **selected model**, which becomes the next stage's incoming model. Report ΔELPD relative to
the incoming model, name both in the text, and state why the selected model won under the
stage's rule — including candidates the CV cannot separate from it. Readers get lost when a
table only says "carried".

`sdmTMB_cv()` down-weights held-out rows to zero rather than deleting them, which is what keeps
every time step present for an `ar1`/`rw` field. Do not replace it with a loop that subsets the
data — deleting rows can empty a year and quietly change the model being validated.

Log-likelihood, RMSE and MAE do not have to agree, and where they do not the disagreement is
informative. Log-likelihood is sensitive to the whole predictive distribution, including the
zeros; RMSE is dominated by the largest catches, since it squares the errors; MAE weights every
station equally and is the most robust to the long right tail. A candidate that wins on
log-likelihood but not RMSE predicts the *shape* of the catch distribution well while missing
some large hauls — for an index built by integrating a predicted field, that is usually the
trade worth making.

## The assessment constraint on the spatiotemporal structure

Statistical fit is not the only criterion here. Total and length-group indices, read as
descriptions of the stock, use `spatiotemporal = "ar1"` and **no** year fixed effect. An index
that feeds a state-space assessment model — **SPiCT above all**, and also SAM or a state-space
JABBA — defaults to `spatiotemporal = "iid"` with **year as a fixed effect**
(`formula = value ~ 0 + fyear + ...`, with `fyear` a precomputed factor column, never inline `factor(year)`). Advise this whenever `ASSESSMENT_MODEL` is SPiCT,
without waiting to be asked.

Why: an `ar1` or `rw` field, a smoother on year (`s(year)`), or `time_varying = ~ 1` all borrow
strength across years, so each year's estimate is pulled towards its neighbours. That is
smoothing, and SPiCT already smooths: it treats biomass as a latent state with process error
(`sdb`) and the index as an observation of it with observation error (`sdi`). A pre-smoothed
index therefore

1. is **smoothed twice**, and SPiCT attributes too much of the variation to the latent state;
2. carries **autocorrelated observation errors**, which breaks the independence the OSA residual
   tests assume (Ljung–Box in `plotspict.diagnostic()`); and
3. has **understated inter-annual variability and standard errors**, so `sdi` is
   underestimated, `stdevfacI` is too small, and the advice confidence intervals are too narrow.

With an `iid` field and year as a fixed effect, each year's level is estimated from that year's
data alone, and its standard error — larger than under `ar1`, as it should be — goes to SPiCT as
`stdevfacI`. Let the assessment model separate process from observation noise.

If cross-validation prefers `ar1` for the assessment index, say so in the text and carry `iid`
anyway, with the reason — see the next section. If a year has too few positive catches for its
year effect to be estimated, report it and drop that year from the hand-off (SPiCT handles a
missing year) rather than returning to `ar1`. For an assessment model that is not state-space
(e.g. gadget3), the same independence argument applies to its likelihood, so prefer `iid` + year
there too; confirm with the assessment lead.

A third configuration is common in existing survey indices: **a year fixed effect with an AR1
field**. The year effect leaves the annual mean free, as in `iid` + year, while the AR1 field
correlates only the spatial deviations from one year to the next, which helps a sparsely sampled
year borrow its spatial pattern from its neighbours. The annual mean is not smoothed, so it
meets the assessment constraint; the cost is a parameter per year and an AR1 correlation that
can approach 1 when the year effect absorbs the common signal. Validate it beside the other
two (`<stock>-5-validate.qmd` stage 2: "AR1 + year effect", read against "AR1"), and include it whenever
the index replaces one that used it. Build the year factor as a column (`fyear`), never as
`factor(year)` in the formula, when `extra_time` is used.

## When the carried-forward model is not the winner

This is common and legitimate: comparability across documents, an assessment requirement, or a
model simple enough to converge every year. **Record the gap, do not hide it.** Read the
difference from the table and state it, so the document says "AIC prefers X by N units; Y is
carried forward because …" rather than implying the choice followed from the selection.

```r
carried <- "Full model"
gap <- sel$table$deltaAIC[match(carried, sel$table$model)]
```

Note the idiom: matched **by label**, not by row position. The table is sorted by the metric,
so `sel$table$AIC[1] - sel$table$AIC[2]` is best-minus-runner-up regardless of which model you
meant, and it is negative by construction whichever way the comparison actually falls. The same
applies to correlation matrices and any other lookup in a rendered document: index by name, and
guard the lookup so a candidate that failed to fit produces a dash in a sentence rather than an
error at the end of a long render.

## Combining surveys and seasons

Surveys run in different seasons (an autumn ecosystem survey and a winter survey, say) can be
combined into one index or kept as separate seasonal indices. Settle four things, in order, and
record each in `ai/memory/`:

1. **The index year.** Decide which surveys share a time step and set
   `INDEX_YEAR_START_MONTH` / `INDEX_YEAR_LABEL` (`data-filtering.md`). The data report's
   index-year table shows the mapping; `ASSESSMENT_INDEX_TIMING` is a fraction of that year.
2. **Catchability.** Surveys differ in gear rigging, timing and behaviour of the stock, so give
   them a fixed catchability factor (`SURVEY_EFFECT: true` → `fsurvey`) and predict at a stated
   `REFERENCE_SURVEY`. It identifies only from years and areas the surveys share; read the
   `design_balance()` tables first.
3. **Spatial pattern.** If the stock is distributed differently in the two seasons, a
   survey-specific spatial deviation field lets each survey depart from the shared pattern:
   numeric indicator columns for the non-reference surveys in `spatial_varying`, **with the
   `fsurvey` fixed effect kept in the formula**. The deviation field has mean zero; without the
   fixed effect, the average catchability difference is forced into a penalised field. A factor
   in `spatial_varying` behaves differently between sdmTMB versions (the intercept column is
   now dropped automatically), which is why the template builds indicator columns. Treat the
   field as a sensitivity (`<stock>-5-validate.qmd`, `run_survey_field`), like the barrier mesh.
4. **One index or two.** A combined index predicts at the reference survey. Separate seasonal
   indices predict the same fit once per survey and are separate assessment inputs with their
   own timing; never average them into one series after the fact.

## Stacked class models

Size-, sex- or maturity-class products (legal-size males, mature females, length groups) can be
fitted one class at a time, or as **one stacked model**: one row per station and class, the
response the class's catch, class-specific smooths (`s(depth, by = fclass)`) and class-specific
year effects (`time_varying = ~ 0 + fclass` with `time_varying_type = "rw0"`, or `fyear:fclass`).
It borrows strength between classes and gives all products one structure, which helps sparse
classes converge.

Its assumption is easy to miss: **the spatial and spatiotemporal fields are shared by all
classes**, so all classes are assumed to have the same spatial pattern, varying only in level
and depth response. That is doubtful for sexually or ontogenetically segregating species.
Alternatives, in increasing cost:

- class-specific spatial fields: `spatial_varying = ~ 0 + fclass` with `spatial = "off"` (each
  level then has its own field; leaving `spatial = "on"` duplicates the intercept field);
- separate fits per class (the index-wise default for length groups, `get_index_split()`);
- a multivariate model with correlated class fields, e.g.
  [tinyVAST](https://github.com/vast-lib/tinyVAST) or spatioTemporalIndices
  ([Breivik et al. 2021](https://nr.no/en/publication/1927756)), for abundance-at-length.

Build the stacked frame by expanding **every retained station** to every class with zeros for
absent classes. A positive station without individual data is never zero in any class: it
carries its imputed, flagged shares or is dropped from the class model (`data-filtering.md`). Compare a stacked
model with separate fits on the index each produces; they are fitted to different response
data, so AIC does not compare them.

## Caching and resumability

Selection is the slowest thing in the project, so it is the most likely to be interrupted.

- `cache_dir` writes **one `.rds` per candidate**. A failure on the last candidate then costs
  one candidate, not the whole ladder. Use a different `cache_prefix` per stage.
- `only = "<candidate name>"` computes just that candidate and reads the rest from cache. This
  is what lets a long ladder be spread across several R sessions: a large spatiotemporal fit
  can peak at several GB, and a dozen of them accumulating in one process exhausts memory, at
  which point candidates start failing for reasons that have nothing to do with the model.
- Free each fit between candidates in any hand-written loop (`rm(m); gc()`); `sdmTMB_selection()`
  keeps only the summary and the fit you asked it to keep.
- **Key each stage's cache to the settings it holds fixed.** Append a short hash of those
  settings (mesh cutoff, family, formula, fields, data version) to the stage's `cache_prefix`,
  so a changed upstream choice cannot silently reuse stale candidate fits. Leave the setting
  the stage *varies* out of its own key — otherwise changing `MESH_CUTOFF_KM` in the config
  invalidates the mesh ladder that chose it.
- **Compare candidate indices on one fixed selection grid**, independent of `GRID_KM`, and
  scale by that grid's cell area. Otherwise a grid change between renders moves every index and
  the comparison measures the grid, not the candidate.

When a stage takes hours, run each candidate (and its fold fits) as a separate server process
that writes its own cache and log, assemble the stage with its decision rule in another small
process, and let the validate document only read the results. A crash then costs one candidate,
stages run unattended, and the same code runs on a cluster as one job-array task per candidate.
Write the stage decisions to one file and from there into `config.yaml`, so the report follows
the selection without a hand-copied specification. See `pipeline.md`.

See `rendering.md` for the render-side toggles and the screen-session discipline.

## What the document must end with

A short "Decision" section stating the chosen formula, family, spatiotemporal structure, mesh
cutoff and barrier choice; the evidence (which table, which metric, by how much); and — where
the choice was not the table's winner — why. Record it in `ai/memory/` as a decision. That
paragraph is what a reviewer reads.

## References

- Breiman, L., Friedman, J. H., Olshen, R. A., and Stone, C. J. 1984. Classification and
  Regression Trees. Wadsworth, Belmont, CA.
- Hastie, T., Tibshirani, R., and Friedman, J. 2009. The Elements of Statistical Learning: Data
  Mining, Inference, and Prediction. 2nd edn. Springer, New York.
  <https://doi.org/10.1007/978-0-387-84858-7>
- Hurtado-Ferro, F., Szuwalski, C. S., Valero, J. L., *et al.* 2015. Looking in the rear-view
  mirror: bias and retrospective patterns in integrated, age-structured stock assessment
  models. ICES Journal of Marine Science, 72: 99–110. <https://doi.org/10.1093/icesjms/fsu198>
- Mohn, R. 1999. The retrospective problem in sequential population analysis: an investigation
  using cod fishery and simulated data. ICES Journal of Marine Science, 56: 473–488.
  <https://doi.org/10.1006/jmsc.1999.0481>
- Breivik, O. N., *et al.* 2021. Predicting
  abundance indices in areas without coverage with a latent spatio-temporal Gaussian model.
  ICES Journal of Marine Science, 78: 2031–2042. <https://nr.no/en/publication/1927756>
- Thorson, J. T. 2018. Three problems with the conventional delta-model for biomass sampling
  data, and a computationally efficient alternative. Canadian Journal of Fisheries and Aquatic
  Sciences, 75: 1369–1382. <https://doi.org/10.1139/cjfas-2017-0266>
- Vehtari, A., Gelman, A., and Gabry, J. 2017. Practical Bayesian model evaluation using
  leave-one-out cross-validation and WAIC. Statistics and Computing, 27: 1413–1432.
  <https://doi.org/10.1007/s11222-016-9696-4>
- Roberts, D. R., et al. 2017. Cross-validation strategies for data with temporal, spatial,
  hierarchical, or phylogenetic structure. Ecography, 40: 913–929.
- Valavi, R., Elith, J., Lahoz-Monfort, J. J., and Guillera-Arroita, G. 2019. blockCV: an R
  package for generating spatially or environmentally separated folds for k-fold
  cross-validation of species distribution models. Methods in Ecology and Evolution, 10: 225–232.
- Yates, L. A., Aandahl, Z., Richards, S. A., and Brook, B. W. 2023. Cross validation for model
  selection: a review with examples from ecology. Ecological Monographs, 93: e1557.
  <https://doi.org/10.1002/ecm.1557>
