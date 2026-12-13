# Guadiana database — `observatorio` schema (v1, 13 Dec 2026)

Reservoir storage observatory: water surface area from Sentinel-2 combined with official stage (water level) and
volume from SNIRH (APA, Portugal). Source: project [monsaraz-agua-alqueva](https://github.com/gustavosanta-star/monsaraz-agua-alqueva),
10 reservoirs (Alqueva, Pedrógão, Caia, Abrilongo, Lucefécit, Vigia, Monte Novo, Enxoé, Odeleite, Beliche), 2017–2025.
All geometries in EPSG:25829 (reprojected from WGS84 during the load). Table and column names in Portuguese.

## Principle

Same as the `rotura` schema: **observations are loaded; everything derived from them is recomputed in SQL**
(nearest-day stage for each image, area–stage curves, outliers, volume from satellite) and checked against the
results of the original Python pipeline, kept in `controlo_pipeline` for validation only.

## Tables

| Table | Rows | Content |
|---|---|---|
| `albufeira` | 10 | reservoir, SNIRH station (point), envelope (max water extent, JRC), water core (S2), area measured in Earth Engine |
| `snirh_diario` | 24,608 | daily official stage (m) and volume (hm³) |
| `validacao_cota` | 24,557 | pipeline check of each stage value against volume or neighbouring days (derived; kept apart) |
| `imagem_s2` | 7,207 | Sentinel-2 L2A dates analysed (daily mosaic, < 40 % cloud) |
| `area_agua` | 11,037 | water area per image and index: `mndwi20` (MNDWI > 0, 20 m, all dates), `ndwi10` (NDWI > −0.1, 10 m, gap-free dates) |
| `qualidade_nucleo` | 7,382 | share of the permanent water core seen as water (JRC and S2 cores); < 98 % flags a suspect image |
| `controlo_pipeline` | 10 | pipeline results (steps 16 and 20), used only to validate the SQL |

## Analysis (`queries/05_observatorio.sql`)

- PL/pgSQL functions: least-squares polynomial fit (normal equations, Gauss–Jordan), robust fit with
  3.5 × MAD rejection, integral, derivative, bisection inversion.
- `v_imagem_cota`: each image with the official stage of the nearest day (≤ 3 days), its validation and the core check.
- `mv_curva_area_cota`: area–stage curves A(h), quadratic, by two methods — `p16_mndwi20` (pipeline step 16) and
  `p20_ndwi10` (step 20: validated stage + core filter).
- `mv_curva_volume`: official volume–stage curve V(h), cubic; dV/dh is the official surface area.
- `v_comparacao_areas`: satellite area vs official area (dV/dh) over the common stage range.
- `v_serie_volume_referencia`: volume series from a single reference, V = V_ref + ∫A dh (step 16).
- `mv_volume_satelite`: **the observatory product** — stage and volume estimated from the water area alone
  (A → h by inverting the curve, h → V by the official curve), next to the official values.
- `mv_estado_albufeiras`: latest state of each reservoir, with geometry, for ArcGIS Pro.
- `v_resumo_observatorio`: SQL vs pipeline.

## Validation

9 of 10 reservoirs match the pipeline exactly (number of dates, outliers, curve coefficients, r, area ratio,
volume RMSE, and the step-20 filtered dates and r). **Abrilongo** matches everything except the volume RMSE
(1.44 vs 1.56 hm³): SNIRH volumes there are computed from stage by an official table, so they fall almost exactly
on a curve, the MAD tends to zero and the outlier rejection becomes driven by rounding errors (the Python fit itself
oscillates between iterations). The SQL uses a minimum MAD of 0.001 hm³ for volume curves, which makes the result stable.

Data issue found by cross-checking: SNIRH reports **25 hm³ for Alqueva on 2021-07-18**, on a day with ~3,500 hm³.
Official volumes rejected by the V(h) fit are excluded when measuring the product error.
