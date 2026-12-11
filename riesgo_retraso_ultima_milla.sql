/* =========================================================================
   PROYECTO: Predicción de tiempos de entrega y riesgo de retraso en última milla
   Autor: Ulises Salvador Aguilar Reyes
   Motor: MySQL 8.x
   ========================================================================= */

SET SESSION cte_max_recursion_depth = 1000;

-- 0. LIMPIEZA
DROP VIEW  IF EXISTS vw_sim;
DROP VIEW  IF EXISTS vw_score;
DROP VIEW  IF EXISTS vw_entregas;
DROP TABLE IF EXISTS pesos_riesgo;
DROP TABLE IF EXISTS entregas_features;
DROP TABLE IF EXISTS entregas;
DROP TABLE IF EXISTS repartidores;
DROP TABLE IF EXISTS zonas;

-- 1. TABLAS DIMENSIÓN
CREATE TABLE zonas (
    zona_id             INT PRIMARY KEY,
    nombre_zona         VARCHAR(40) NOT NULL,
    tipo_zona           VARCHAR(15) NOT NULL,     -- Centro, Residencial, Periferia
    distancia_centro_km DECIMAL(4,1) NOT NULL,
    nivel_trafico       TINYINT NOT NULL           -- 1 = bajo, 2 = medio, 3 = alto
);

CREATE TABLE repartidores (
    repartidor_id    INT PRIMARY KEY,
    nombre           VARCHAR(40) NOT NULL,
    antiguedad_meses INT NOT NULL,
    tipo_vehiculo    VARCHAR(15) NOT NULL        -- Moto, Bicicleta, Auto
);

-- 2. TABLA DE HECHOS
CREATE TABLE entregas (
    entrega_id           INT PRIMARY KEY,
    zona_id              INT NOT NULL,
    repartidor_id        INT NOT NULL,
    fecha_pedido         DATETIME NOT NULL,
    distancia_km         DECIMAL(5,1) NOT NULL,
    peso_kg              DECIMAL(5,1) NOT NULL,
    clima                VARCHAR(10) NOT NULL,     -- Soleado, Nublado, Lluvia
    tiempo_prometido_min INT NOT NULL,
    fecha_prometida      DATETIME NOT NULL,
    fecha_entrega_real   DATETIME NOT NULL,
    FOREIGN KEY (zona_id)       REFERENCES zonas(zona_id),
    FOREIGN KEY (repartidor_id) REFERENCES repartidores(repartidor_id)
);

-- 3. DATOS DE DIMENSIONES
INSERT INTO zonas VALUES
(1, 'Centro Histórico',    'Centro',      0.5, 3),
(2, 'Las Américas',        'Residencial', 3.2, 2),
(3, 'Chapultepec Norte',   'Residencial', 2.8, 2),
(4, 'Félix Ireta',         'Residencial', 4.5, 1),
(5, 'Ciudad Industrial',   'Periferia',   7.9, 2),
(6, 'Villas del Pedregal', 'Periferia',   9.4, 1),
(7, 'Santa María',         'Periferia',   8.1, 1),
(8, 'Av. Madero Poniente', 'Centro',      1.2, 3);

INSERT INTO repartidores VALUES
(1,  'Repartidor 01',  3, 'Moto'),
(2,  'Repartidor 02', 24, 'Moto'),
(3,  'Repartidor 03', 12, 'Bicicleta'),
(4,  'Repartidor 04',  5, 'Moto'),
(5,  'Repartidor 05', 36, 'Auto'),
(6,  'Repartidor 06',  8, 'Bicicleta'),
(7,  'Repartidor 07', 18, 'Moto'),
(8,  'Repartidor 08',  2, 'Auto'),
(9,  'Repartidor 09', 30, 'Moto'),
(10, 'Repartidor 10',  6, 'Moto'),
(11, 'Repartidor 11', 48, 'Auto'),
(12, 'Repartidor 12', 10, 'Bicicleta');

-- 4. GENERACIÓN DE 800 ENTREGAS (datos sintéticos reproducibles)
INSERT INTO entregas
(entrega_id, zona_id, repartidor_id, fecha_pedido, distancia_km, peso_kg,
 clima, tiempo_prometido_min, fecha_prometida, fecha_entrega_real)
WITH RECURSIVE seq AS (
    SELECT 1 AS n
    UNION ALL
    SELECT n + 1 FROM seq WHERE n < 800
),
base AS (
    SELECT
        n,
        1 + MOD(CRC32(CONCAT('z', n)), 8)  AS zona_id,
        1 + MOD(CRC32(CONCAT('r', n)), 12) AS repartidor_id,
        CAST('2026-01-01 08:00:00' AS DATETIME)
            + INTERVAL MOD(CRC32(CONCAT('d', n)), 90)  DAY
            + INTERVAL MOD(CRC32(CONCAT('h', n)), 600) MINUTE AS fecha_pedido,
        ROUND(1   + MOD(CRC32(CONCAT('k', n)), 120) / 10, 1) AS distancia_km,
        ROUND(0.5 + MOD(CRC32(CONCAT('p', n)), 150) / 10, 1) AS peso_kg,
        CASE
            WHEN MOD(CRC32(CONCAT('c', n)), 100) < 60 THEN 'Soleado'
            WHEN MOD(CRC32(CONCAT('c', n)), 100) < 80 THEN 'Nublado'
            ELSE 'Lluvia'
        END AS clima,
        CAST(MOD(CRC32(CONCAT('e', n)), 21) AS SIGNED) - 10 AS ruido
    FROM seq
),
calc AS (
    SELECT b.*, z.nivel_trafico, r.antiguedad_meses, r.tipo_vehiculo,
           CAST(25 + ROUND(b.distancia_km * 3.8) AS SIGNED) AS prom_min
    FROM base b
    JOIN zonas z        ON b.zona_id = z.zona_id
    JOIN repartidores r ON b.repartidor_id = r.repartidor_id
)
SELECT
    n, zona_id, repartidor_id, fecha_pedido, distancia_km, peso_kg, clima,
    prom_min,
    fecha_pedido + INTERVAL prom_min MINUTE,
    fecha_pedido + INTERVAL CAST(ROUND(
          10
        + distancia_km * 3.6
        + nivel_trafico * 3
        + CASE clima WHEN 'Lluvia' THEN 9 WHEN 'Nublado' THEN 2 ELSE 0 END
        + CASE WHEN HOUR(fecha_pedido) BETWEEN 12 AND 14
                 OR HOUR(fecha_pedido) >= 17 THEN 6 ELSE 0 END
        + CASE WHEN antiguedad_meses < 6 THEN 5 ELSE 0 END
        + CASE WHEN peso_kg > 10 THEN 3 ELSE 0 END
        + CASE WHEN tipo_vehiculo = 'Bicicleta' THEN 3 ELSE 0 END
        + ruido
    ) AS SIGNED) MINUTE
FROM calc;

-- 5. VISTA BASE
CREATE VIEW vw_entregas AS
SELECT
    e.entrega_id, e.zona_id, z.nombre_zona, z.tipo_zona, z.nivel_trafico,
    e.repartidor_id, r.antiguedad_meses, r.tipo_vehiculo,
    e.fecha_pedido, e.distancia_km, e.peso_kg, e.clima,
    e.tiempo_prometido_min,
    TIMESTAMPDIFF(MINUTE, e.fecha_pedido, e.fecha_entrega_real)    AS tiempo_real_min,
    TIMESTAMPDIFF(MINUTE, e.fecha_prometida, e.fecha_entrega_real) AS retraso_min,
    CASE WHEN e.fecha_entrega_real > e.fecha_prometida THEN 1 ELSE 0 END AS es_retraso
FROM entregas e
JOIN zonas z        ON e.zona_id = z.zona_id
JOIN repartidores r ON e.repartidor_id = r.repartidor_id;

-- 6. CONSULTAS DE VALIDACIÓN
-- 6.1 Conteo de registros
SELECT 'zonas' AS tabla, COUNT(*) AS filas FROM zonas
UNION ALL SELECT 'repartidores', COUNT(*) FROM repartidores
UNION ALL SELECT 'entregas',     COUNT(*) FROM entregas;

-- 6.2 Vista previa
SELECT * FROM vw_entregas LIMIT 10;

-- 6.3 Tasa de retraso global y estadísticos del tiempo real
SELECT
    COUNT(*)                                                     AS total_entregas,
    SUM(es_retraso)                                              AS entregas_retrasadas,
    ROUND(AVG(es_retraso) * 100, 2)                              AS tasa_retraso_pct,
    ROUND(AVG(tiempo_real_min), 1)                               AS tiempo_real_prom_min,
    ROUND(AVG(CASE WHEN es_retraso = 1 THEN retraso_min END), 1) AS retraso_prom_min
FROM vw_entregas;

-- 6.4 Tasa de retraso por zona
SELECT nombre_zona, nivel_trafico,
       COUNT(*) AS entregas,
       ROUND(AVG(es_retraso) * 100, 2) AS tasa_retraso_pct
FROM vw_entregas
GROUP BY nombre_zona, nivel_trafico
ORDER BY tasa_retraso_pct DESC;

-- 6.5 Tasa de retraso por clima
SELECT clima, COUNT(*) AS entregas,
       ROUND(AVG(es_retraso) * 100, 2) AS tasa_retraso_pct
FROM vw_entregas
GROUP BY clima
ORDER BY tasa_retraso_pct DESC;

/* =========================================================================
   SECCIÓN 5: ANÁLISIS EXPLORATORIO (usa vw_entregas)
   ========================================================================= */

-- 5.1 Estadísticos descriptivos
SELECT 'tiempo_real_min' AS variable, COUNT(*) AS n,
       MIN(tiempo_real_min) AS minimo,
       ROUND(AVG(tiempo_real_min),1) AS promedio,
       ROUND(STDDEV_SAMP(tiempo_real_min),1) AS desv_est,
       MAX(tiempo_real_min) AS maximo
FROM vw_entregas
UNION ALL
SELECT 'retraso_min', COUNT(*), MIN(retraso_min), ROUND(AVG(retraso_min),1),
       ROUND(STDDEV_SAMP(retraso_min),1), MAX(retraso_min)
FROM vw_entregas
UNION ALL
SELECT 'distancia_km', COUNT(*), MIN(distancia_km), ROUND(AVG(distancia_km),1),
       ROUND(STDDEV_SAMP(distancia_km),1), MAX(distancia_km)
FROM vw_entregas;

-- 5.2 Cuartiles y P90 del tiempo real
WITH r AS (
    SELECT tiempo_real_min AS t,
           ROW_NUMBER() OVER (ORDER BY tiempo_real_min) AS rn,
           COUNT(*) OVER () AS n
    FROM vw_entregas
)
SELECT
    MIN(CASE WHEN rn >= CEIL(0.25*n) THEN t END) AS q1,
    MIN(CASE WHEN rn >= CEIL(0.50*n) THEN t END) AS mediana,
    MIN(CASE WHEN rn >= CEIL(0.75*n) THEN t END) AS q3,
    MIN(CASE WHEN rn >= CEIL(0.90*n) THEN t END) AS p90
FROM r;

-- 5.3 Valores atípicos del tiempo real (regla del rango intercuartílico)
WITH r AS (
    SELECT tiempo_real_min AS t,
           ROW_NUMBER() OVER (ORDER BY tiempo_real_min) AS rn,
           COUNT(*) OVER () AS n
    FROM vw_entregas
),
q AS (
    SELECT MIN(CASE WHEN rn >= CEIL(0.25*n) THEN t END) AS q1,
           MIN(CASE WHEN rn >= CEIL(0.75*n) THEN t END) AS q3
    FROM r
)
SELECT q.q1, q.q3, q.q3 - q.q1 AS iqr,
       q.q1 - 1.5*(q.q3 - q.q1) AS limite_inferior,
       q.q3 + 1.5*(q.q3 - q.q1) AS limite_superior,
       SUM(v.tiempo_real_min > q.q3 + 1.5*(q.q3 - q.q1)) AS atipicos_altos,
       SUM(v.tiempo_real_min < q.q1 - 1.5*(q.q3 - q.q1)) AS atipicos_bajos
FROM vw_entregas v
CROSS JOIN q
GROUP BY q.q1, q.q3;

-- 5.4 Histograma del tiempo real (rangos de 10 min)
SELECT CONCAT(b * 10, '-', b * 10 + 9) AS rango_min,
       COUNT(*) AS entregas,
       ROUND(100 * COUNT(*) / (SELECT COUNT(*) FROM vw_entregas), 1) AS pct
FROM (SELECT FLOOR(tiempo_real_min / 10) AS b FROM vw_entregas) x
GROUP BY b
ORDER BY b;

-- 5.5 Tasa de retraso por segmento (hora, vehículo, antigüedad, distancia, peso)
SELECT 'Hora' AS variable, categoria, COUNT(*) AS entregas,
       ROUND(AVG(es_retraso)*100,2) AS tasa_retraso_pct
FROM (
    SELECT CASE WHEN HOUR(fecha_pedido) BETWEEN 12 AND 14
                  OR HOUR(fecha_pedido) >= 17 THEN 'Pico' ELSE 'Valle' END AS categoria,
           es_retraso
    FROM vw_entregas
) t_hora
GROUP BY categoria
UNION ALL
SELECT 'Vehículo', tipo_vehiculo, COUNT(*), ROUND(AVG(es_retraso)*100,2)
FROM vw_entregas GROUP BY tipo_vehiculo
UNION ALL
SELECT 'Antigüedad', categoria, COUNT(*), ROUND(AVG(es_retraso)*100,2)
FROM (
    SELECT CASE WHEN antiguedad_meses < 6 THEN '< 6 meses'
                WHEN antiguedad_meses < 24 THEN '6-23 meses' ELSE '24+ meses' END AS categoria,
           es_retraso
    FROM vw_entregas
) t_ant
GROUP BY categoria
UNION ALL
SELECT 'Distancia', categoria, COUNT(*), ROUND(AVG(es_retraso)*100,2)
FROM (
    SELECT CASE WHEN distancia_km < 4 THEN '< 4 km'
                WHEN distancia_km < 8 THEN '4-7.9 km' ELSE '8+ km' END AS categoria,
           es_retraso
    FROM vw_entregas
) t_dist
GROUP BY categoria
UNION ALL
SELECT 'Peso', categoria, COUNT(*), ROUND(AVG(es_retraso)*100,2)
FROM (
    SELECT CASE WHEN peso_kg > 10 THEN '> 10 kg' ELSE '<= 10 kg' END AS categoria,
           es_retraso
    FROM vw_entregas
) t_peso
GROUP BY categoria;

-- 5.6 Correlaciones de Pearson con el tiempo real
SELECT
 ROUND((AVG(distancia_km*tiempo_real_min) - AVG(distancia_km)*AVG(tiempo_real_min))
   / (STDDEV_POP(distancia_km)*STDDEV_POP(tiempo_real_min)),3) AS corr_distancia,
 ROUND((AVG(nivel_trafico*tiempo_real_min) - AVG(nivel_trafico)*AVG(tiempo_real_min))
   / (STDDEV_POP(nivel_trafico)*STDDEV_POP(tiempo_real_min)),3) AS corr_trafico,
 ROUND((AVG(peso_kg*tiempo_real_min) - AVG(peso_kg)*AVG(tiempo_real_min))
   / (STDDEV_POP(peso_kg)*STDDEV_POP(tiempo_real_min)),3) AS corr_peso,
 ROUND((AVG(antiguedad_meses*tiempo_real_min) - AVG(antiguedad_meses)*AVG(tiempo_real_min))
   / (STDDEV_POP(antiguedad_meses)*STDDEV_POP(tiempo_real_min)),3) AS corr_antiguedad
FROM vw_entregas;

/* =========================================================================
   SECCIÓN 6: INGENIERÍA DE VARIABLES Y PUNTUACIÓN
   ========================================================================= */
DROP VIEW  IF EXISTS vw_score;
DROP TABLE IF EXISTS pesos_riesgo;
DROP TABLE IF EXISTS entregas_features;

-- 6.1 Banderas de riesgo + partición temporal (train: antes del 1-mar-2026)
CREATE TABLE entregas_features AS
SELECT
    entrega_id, fecha_pedido,
    CASE WHEN fecha_pedido < '2026-03-01' THEN 'train' ELSE 'test' END AS muestra,
    CASE WHEN clima = 'Lluvia'          THEN 1 ELSE 0 END AS f_lluvia,
    CASE WHEN HOUR(fecha_pedido) BETWEEN 12 AND 14
           OR HOUR(fecha_pedido) >= 17  THEN 1 ELSE 0 END AS f_pico,
    CASE WHEN antiguedad_meses < 6      THEN 1 ELSE 0 END AS f_novato,
    CASE WHEN nivel_trafico = 3         THEN 1 ELSE 0 END AS f_trafico_alto,
    CASE WHEN peso_kg > 10              THEN 1 ELSE 0 END AS f_peso_alto,
    CASE WHEN distancia_km < 8          THEN 1 ELSE 0 END AS f_dist_corta,
    tiempo_real_min, retraso_min, es_retraso
FROM vw_entregas;

-- 6.2 Pesos: odds ratio de cada bandera SOLO con entrenamiento; puntos = 5 * ln(OR)
CREATE TABLE pesos_riesgo AS
SELECT factor, ret_con, pun_con, ret_sin, pun_sin,
       ROUND((ret_con / pun_con) / (ret_sin / pun_sin), 2) AS odds_ratio,
       CAST(ROUND(5 * LN((ret_con / pun_con) / (ret_sin / pun_sin))) AS SIGNED) AS puntos
FROM (
    SELECT factor,
           SUM(valor * es_retraso)             AS ret_con,
           SUM(valor * (1 - es_retraso))       AS pun_con,
           SUM((1 - valor) * es_retraso)       AS ret_sin,
           SUM((1 - valor) * (1 - es_retraso)) AS pun_sin
    FROM (
        SELECT 'lluvia' AS factor, f_lluvia AS valor, es_retraso
          FROM entregas_features WHERE muestra = 'train'
        UNION ALL SELECT 'pico',         f_pico,         es_retraso FROM entregas_features WHERE muestra = 'train'
        UNION ALL SELECT 'novato',       f_novato,       es_retraso FROM entregas_features WHERE muestra = 'train'
        UNION ALL SELECT 'trafico_alto', f_trafico_alto, es_retraso FROM entregas_features WHERE muestra = 'train'
        UNION ALL SELECT 'peso_alto',    f_peso_alto,    es_retraso FROM entregas_features WHERE muestra = 'train'
        UNION ALL SELECT 'dist_corta',   f_dist_corta,   es_retraso FROM entregas_features WHERE muestra = 'train'
    ) u
    GROUP BY factor
) t;

-- 6.3 Vista con la puntuación de riesgo por entrega
CREATE VIEW vw_score AS
SELECT f.*,
       f.f_lluvia * w.p_lluvia + f.f_pico * w.p_pico + f.f_novato * w.p_novato
     + f.f_trafico_alto * w.p_trafico + f.f_peso_alto * w.p_peso
     + f.f_dist_corta * w.p_dist AS score
FROM entregas_features f
CROSS JOIN (
    SELECT MAX(CASE WHEN factor = 'lluvia'       THEN puntos END) AS p_lluvia,
           MAX(CASE WHEN factor = 'pico'         THEN puntos END) AS p_pico,
           MAX(CASE WHEN factor = 'novato'       THEN puntos END) AS p_novato,
           MAX(CASE WHEN factor = 'trafico_alto' THEN puntos END) AS p_trafico,
           MAX(CASE WHEN factor = 'peso_alto'    THEN puntos END) AS p_peso,
           MAX(CASE WHEN factor = 'dist_corta'   THEN puntos END) AS p_dist
    FROM pesos_riesgo
) w;

-- 6.4 Pesos obtenidos
SELECT * FROM pesos_riesgo ORDER BY puntos DESC;

-- 6.5 Resumen por muestra
SELECT muestra, COUNT(*) AS entregas, ROUND(AVG(es_retraso)*100,2) AS tasa_retraso_pct,
       MIN(score) AS score_min, ROUND(AVG(score),1) AS score_prom, MAX(score) AS score_max
FROM vw_score GROUP BY muestra;

-- 6.6 ¿Las brechas entre zonas se explican por composición?
SELECT v.nombre_zona, v.nivel_trafico, COUNT(*) AS entregas,
       ROUND(100*AVG(f.f_lluvia),1)  AS pct_lluvia,
       ROUND(100*AVG(f.f_pico),1)    AS pct_pico,
       ROUND(100*AVG(f.f_novato),1)  AS pct_novato,
       ROUND(100*AVG(f.es_retraso),2) AS tasa_obs_pct
FROM entregas_features f
JOIN vw_entregas v ON v.entrega_id = f.entrega_id
GROUP BY v.nombre_zona, v.nivel_trafico
ORDER BY tasa_obs_pct DESC;

/* =========================================================================
   SECCIÓN 7: EVALUACIÓN (solo muestra de prueba)
   ========================================================================= */

-- 7.1 Tasa de retraso, lift y captura acumulada por quintil (1 = mayor riesgo)
WITH t AS (
    SELECT score, es_retraso, NTILE(5) OVER (ORDER BY score DESC) AS quintil
    FROM vw_score WHERE muestra = 'test'
),
g AS (
    SELECT quintil, COUNT(*) AS entregas, SUM(es_retraso) AS retrasos,
           ROUND(AVG(es_retraso)*100,2) AS tasa_pct,
           MIN(score) AS score_min, MAX(score) AS score_max
    FROM t GROUP BY quintil
)
SELECT quintil, entregas, retrasos, tasa_pct, score_min, score_max,
       ROUND(tasa_pct / (SELECT 100*AVG(es_retraso) FROM vw_score WHERE muestra='test'), 2) AS lift,
       ROUND(100 * SUM(retrasos) OVER (ORDER BY quintil) / SUM(retrasos) OVER (), 1) AS captura_acum_pct
FROM g ORDER BY quintil;

-- 7.2 AUC (comparación por pares; empates cuentan 0.5), en train y test
SELECT p.muestra, COUNT(*) AS pares,
       ROUND(SUM(CASE WHEN p.score > n.score THEN 1
                      WHEN p.score = n.score THEN 0.5 ELSE 0 END) / COUNT(*), 4) AS auc
FROM vw_score p
JOIN vw_score n ON p.muestra = n.muestra AND p.es_retraso = 1 AND n.es_retraso = 0
GROUP BY p.muestra;

-- 7.3 Umbral que maximiza sensibilidad + especificidad - 1 (índice de Youden) en TRAIN
SET @umbral = (
    SELECT umbral FROM (
        SELECT u.umbral,
               SUM(v.score >= u.umbral AND v.es_retraso = 1) / SUM(v.es_retraso = 1)
             + SUM(v.score <  u.umbral AND v.es_retraso = 0) / SUM(v.es_retraso = 0) - 1 AS youden
        FROM (SELECT DISTINCT score AS umbral FROM vw_score WHERE muestra = 'train') u
        JOIN vw_score v ON v.muestra = 'train'
        GROUP BY u.umbral
        ORDER BY youden DESC, u.umbral
        LIMIT 1
    ) m
);
SELECT @umbral AS umbral_elegido;

-- 7.4 Matriz de confusión en TEST con ese umbral
WITH m AS (
    SELECT SUM(score >= @umbral AND es_retraso = 1) AS vp,
           SUM(score >= @umbral AND es_retraso = 0) AS fp,
           SUM(score <  @umbral AND es_retraso = 1) AS fn,
           SUM(score <  @umbral AND es_retraso = 0) AS vn
    FROM vw_score WHERE muestra = 'test'
)
SELECT @umbral AS umbral, vp, fp, fn, vn,
       ROUND(vp/(vp+fp),3) AS precision_pos,
       ROUND(vp/(vp+fn),3) AS sensibilidad,
       ROUND(vn/(vn+fp),3) AS especificidad,
       ROUND((vp+vn)/(vp+fp+fn+vn),3) AS exactitud
FROM m;

/* =========================================================================
   SECCIÓN 8: SIMULACIÓN DE ESCENARIOS Y REGLAS DE NEGOCIO
   ========================================================================= */
-- Parámetros (supuestos del escenario, no datos observados)
SET @c             = 5;   -- MXN por minuto de retraso
SET @k             = 8;   -- minutos que se amplía la promesa en entregas marcadas
SET @c_int         = 6;   -- MXN por entrega con promesa ampliada (fricción comercial)
SET @c_asig        = 10;  -- MXN por reasignación a repartidor con experiencia
SET @efecto_novato = 5;   -- minutos que se ahorran al sustituir a un novato

-- 8.0 Vista con nivel de riesgo (cortes tomados de los quintiles de la Sección 7.2)
DROP VIEW IF EXISTS vw_sim;
CREATE VIEW vw_sim AS
SELECT s.*,
       CASE WHEN score >= 13 THEN 'Alto'
            WHEN score >= 7  THEN 'Medio'
            ELSE 'Bajo' END AS nivel_riesgo,
       GREATEST(retraso_min, 0) AS min_retraso
FROM vw_score s;

-- 8.1 Pérdida esperada E[L] = P(R) * E[S|R] * c por nivel de riesgo (800 entregas)
SELECT nivel_riesgo, COUNT(*) AS entregas,
       ROUND(100*AVG(es_retraso),2)                              AS p_retraso_pct,
       ROUND(AVG(CASE WHEN es_retraso = 1 THEN retraso_min END),1) AS severidad_min,
       ROUND(AVG(min_retraso),2)                                 AS min_esperados,
       ROUND(AVG(min_retraso)*@c,2)                              AS perdida_esperada_mxn,
       ROUND(100*SUM(min_retraso)/(SELECT SUM(min_retraso) FROM vw_sim),1) AS pct_perdida_total
FROM vw_sim
GROUP BY nivel_riesgo
ORDER BY FIELD(nivel_riesgo,'Alto','Medio','Bajo');

-- 8.2 Escenarios de reglas de negocio (800 entregas)
WITH s AS (
    SELECT nivel_riesgo AS nv, f_novato AS nov, retraso_min AS r FROM vw_sim
),
e AS (
    SELECT 'A. Base (sin reglas)' AS escenario, r AS r_nuevo, 0 AS costo_acc FROM s
    UNION ALL SELECT 'B. Ampliar promesa en riesgo Alto',
        r - IF(nv='Alto',@k,0), IF(nv='Alto',@c_int,0) FROM s
    UNION ALL SELECT 'C. Ampliar promesa en riesgo Alto y Medio',
        r - IF(nv<>'Bajo',@k,0), IF(nv<>'Bajo',@c_int,0) FROM s
    UNION ALL SELECT 'D. Repartidor con experiencia en riesgo Alto',
        r - IF(nv='Alto' AND nov=1,@efecto_novato,0),
        IF(nv='Alto' AND nov=1,@c_asig,0) FROM s
    UNION ALL SELECT 'E. B + D',
        r - IF(nv='Alto',@k,0) - IF(nv='Alto' AND nov=1,@efecto_novato,0),
        IF(nv='Alto',@c_int,0) + IF(nv='Alto' AND nov=1,@c_asig,0) FROM s
)
SELECT escenario,
       ROUND(100*AVG(r_nuevo > 0),2)                 AS tasa_retraso_pct,
       SUM(GREATEST(r_nuevo,0))                      AS min_retraso_total,
       ROUND(@c*SUM(GREATEST(r_nuevo,0)),0)          AS costo_retraso,
       ROUND(SUM(costo_acc),0)                       AS costo_acciones,
       ROUND(@c*SUM(GREATEST(r_nuevo,0)) + SUM(costo_acc),0) AS costo_total,
       ROUND(100*(1 - (@c*SUM(GREATEST(r_nuevo,0)) + SUM(costo_acc))
             / (SELECT @c*SUM(min_retraso) FROM vw_sim)),1) AS ahorro_pct
FROM e
GROUP BY escenario
ORDER BY escenario;

-- 8.3 Umbral basado en costos: marcar si score >= t (se elige en TRAIN, se valida en TEST)
SET @t_opt = (
    SELECT t FROM (
        SELECT u.t,
               @c*SUM(GREATEST(v.retraso_min - IF(v.score >= u.t,@k,0),0))
             + @c_int*SUM(v.score >= u.t) AS costo
        FROM vw_score v
        CROSS JOIN (SELECT DISTINCT score AS t FROM vw_score UNION SELECT 99) u
        WHERE v.muestra = 'train'
        GROUP BY u.t
        ORDER BY costo, u.t
        LIMIT 1
    ) m
);
SELECT @t_opt AS umbral_costos;

SELECT muestra, COUNT(*) AS entregas, SUM(score >= @t_opt) AS marcadas,
       ROUND(@c*SUM(GREATEST(retraso_min,0)),0) AS costo_sin_regla,
       ROUND(@c*SUM(GREATEST(retraso_min - IF(score >= @t_opt,@k,0),0))
           + @c_int*SUM(score >= @t_opt),0)     AS costo_con_regla,
       ROUND(100*(1 - (@c*SUM(GREATEST(retraso_min - IF(score >= @t_opt,@k,0),0))
           + @c_int*SUM(score >= @t_opt)) / (@c*SUM(GREATEST(retraso_min,0)))),1) AS ahorro_pct
FROM vw_score
GROUP BY muestra;
