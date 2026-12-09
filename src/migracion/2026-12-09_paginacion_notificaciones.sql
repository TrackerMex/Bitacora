-- ============================================================================
-- Migración 2026-12-09 — Paginación de viajes + notificaciones de planificación
-- BD: MariaDB 11.x (producción: u558294948_main)
--
-- Qué hace (todo idempotente, seguro de re-ejecutar):
--   1. Índices compuestos para el listado paginado de viajes
--      (src/despachos/obtener_viajes.php).
--   2. Tablas del sistema de notificaciones "planificación registrada"
--      (src/notificaciones/*). La detección lee los viajes nuevos que inserta
--      el Planificador; NO usa triggers, así que nunca puede bloquear un INSERT
--      del Planificador.
--
-- Cómo correr: pegar TODO este archivo en phpMyAdmin (pestaña SQL) o por CLI:
--   mysql -h <host> -u <user> -p <bd> < 2026-12-09_paginacion_notificaciones.sql
-- RECOMENDADO: respaldo previo con mysqldump.
-- ============================================================================

-- ── 1. Índices para el listado paginado ────────────────────────────────────

-- Filtro principal: cliente_id IN (...) AND eliminado_at IS NULL
-- AND fecha_inicio <= :hasta AND (fecha_fin >= :desde OR ...).
-- fecha_fin va al final para evaluarse dentro del índice (index condition pushdown).
ALTER TABLE viajes
  ADD INDEX IF NOT EXISTS idx_viajes_cliente_vigentes_fecha
    (cliente_id, eliminado_at, fecha_inicio, fecha_fin);

-- EXISTS/agregados por viaje sobre tramos visibles (no eliminados, no cancelados)
-- y MIN(salida_patio) para ordenar por próxima salida: el índice los cubre.
ALTER TABLE viaje_tramos
  ADD INDEX IF NOT EXISTS idx_viaje_tramos_viaje_visibles
    (viaje_id, eliminado_at, estado, salida_patio);

-- ── 2. Notificaciones ──────────────────────────────────────────────────────

-- Un registro por "lote": cliente + usuario que registró + día de registro.
-- Si el cliente agrega más viajes el mismo día, el lote suma y vuelve a
-- aparecer como no leído con los viajes nuevos.
CREATE TABLE IF NOT EXISTS notificaciones (
  id                  INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  tipo                VARCHAR(40)      NOT NULL,
  cliente_id          INT(10) UNSIGNED NOT NULL,
  creador_usuario_id  INT(10) UNSIGNED NOT NULL DEFAULT 0 COMMENT '0 = viaje sin usuario creador',
  lote_fecha          DATE             NOT NULL,
  total_viajes        INT(10) UNSIGNED NOT NULL DEFAULT 0,
  fecha_viaje_desde   DATE             NULL DEFAULT NULL,
  fecha_viaje_hasta   DATE             NULL DEFAULT NULL,
  ultimo_viaje_id     INT(10) UNSIGNED NOT NULL DEFAULT 0,
  registrado_at       DATETIME         NOT NULL COMMENT 'Último registro de viaje del lote',
  created_at          DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at          DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_notificaciones_lote (tipo, cliente_id, creador_usuario_id, lote_fecha),
  KEY idx_notificaciones_tipo_registrado (tipo, registrado_at),
  CONSTRAINT fk_notificaciones_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Qué viajes ya se notificaron. La PK sobre viaje_id hace la detección
-- idempotente: un viaje nunca se cuenta dos veces.
CREATE TABLE IF NOT EXISTS notificacion_viajes (
  viaje_id         INT(10) UNSIGNED NOT NULL,
  notificacion_id  INT(10) UNSIGNED NOT NULL,
  PRIMARY KEY (viaje_id),
  KEY idx_notificacion_viajes_notificacion (notificacion_id),
  CONSTRAINT fk_notificacion_viajes_notificacion
    FOREIGN KEY (notificacion_id) REFERENCES notificaciones (id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_notificacion_viajes_viaje
    FOREIGN KEY (viaje_id) REFERENCES viajes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Estado de lectura por usuario. viajes_leidos guarda cuántos viajes tenía
-- el lote cuando se leyó: no leídos = total_viajes - viajes_leidos.
CREATE TABLE IF NOT EXISTS notificacion_lecturas (
  usuario_id       INT(10) UNSIGNED NOT NULL,
  notificacion_id  INT(10) UNSIGNED NOT NULL,
  viajes_leidos    INT(10) UNSIGNED NOT NULL DEFAULT 0,
  leida_at         DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (usuario_id, notificacion_id),
  KEY idx_notificacion_lecturas_notificacion (notificacion_id),
  CONSTRAINT fk_notificacion_lecturas_usuario
    FOREIGN KEY (usuario_id) REFERENCES usuarios (id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_notificacion_lecturas_notificacion
    FOREIGN KEY (notificacion_id) REFERENCES notificaciones (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Parámetros del detector.
CREATE TABLE IF NOT EXISTS notificaciones_estado (
  clave       VARCHAR(60) NOT NULL,
  valor       BIGINT      NOT NULL DEFAULT 0,
  updated_at  DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (clave)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Línea base: solo se notifican viajes creados DESPUÉS de esta migración,
-- para no inundar la campana con el histórico.
INSERT IGNORE INTO notificaciones_estado (clave, valor)
SELECT 'planificacion_baseline_viaje_id', COALESCE(MAX(id), 0) FROM viajes;
