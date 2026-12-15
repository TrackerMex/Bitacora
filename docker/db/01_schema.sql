-- ============================================================================
-- Bitacora - esquema base para desarrollo local (MariaDB 11, utf8mb4, InnoDB)
--
-- Reconstruido a partir de las consultas SQL en src/**/*.php y de las
-- migraciones incrementales en src/migracion/*.sql (ya plegadas aqui, de modo
-- que este archivo refleja el estado ACTUAL; no hace falta correrlas despues).
--
-- Pensado para /docker-entrypoint-initdb.d: se ejecuta contra MARIADB_DATABASE,
-- por eso no hay CREATE DATABASE / USE.
--
-- Omitido a proposito: migracion_backup_* (tablas de respaldo de una migracion
-- puntual de produccion).
-- ============================================================================

SET NAMES utf8mb4;
SET FOREIGN_KEY_CHECKS = 0;

-- ----------------------------------------------------------------------------
-- Clientes (multi-tenant)
--   admin_common.php: INSERT (nombre, slug, activo); SELECT ... WHERE slug = ?
--   migrar_historico.php: INSERT ... ON DUPLICATE KEY UPDATE  -> slug UNIQUE
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS clientes (
  id          INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  nombre      VARCHAR(150)     NOT NULL,
  slug        VARCHAR(150)     NOT NULL DEFAULT '',
  activo      TINYINT(1)       NOT NULL DEFAULT 1,
  created_at  DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at  DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_clientes_slug (slug),
  KEY idx_clientes_nombre (nombre),
  KEY idx_clientes_activo (activo)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Usuarios
--   login.php: SELECT id, email, password_hash, nombre, role, activo
--              WHERE LOWER(email) = ?  + password_verify()  (bcrypt, password_hash PASSWORD_DEFAULT)
--   admin_common.php: INSERT ... ON DUPLICATE KEY UPDATE -> email UNIQUE
--   role validado en codigo: admin | editor | lector
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS usuarios (
  id             INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  email          VARCHAR(190)     NOT NULL,
  password_hash  VARCHAR(255)     NOT NULL,
  nombre         VARCHAR(150)     NOT NULL DEFAULT '',
  role           ENUM('admin','editor','lector') NOT NULL DEFAULT 'lector',
  activo         TINYINT(1)       NOT NULL DEFAULT 1,
  created_at     DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at     DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_usuarios_email (email),
  KEY idx_usuarios_role_activo (role, activo)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Unidades (tractos/camiones) por cliente
--   migrar_historico.php: INSERT ... ON DUPLICATE KEY UPDATE -> (cliente_id, economico) UNIQUE
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS unidades (
  id          INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id  INT(10) UNSIGNED NOT NULL,
  economico   VARCHAR(50)      NOT NULL,
  placas      VARCHAR(50)      NULL DEFAULT NULL,
  operador    VARCHAR(150)     NULL DEFAULT NULL,
  telefonos   VARCHAR(255)     NULL DEFAULT NULL,
  equipos     VARCHAR(255)     NULL DEFAULT NULL,
  activo      TINYINT(1)       NOT NULL DEFAULT 1,
  created_at  DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at  DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_unidades_cliente_economico (cliente_id, economico),
  KEY idx_unidades_economico (economico),
  KEY idx_unidades_activo (activo),
  CONSTRAINT fk_unidades_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Relacion usuario <-> cliente (INSERT IGNORE -> PK compuesta)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS usuario_clientes (
  usuario_id  INT(10) UNSIGNED NOT NULL,
  cliente_id  INT(10) UNSIGNED NOT NULL,
  created_at  DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (usuario_id, cliente_id),
  KEY idx_usuario_clientes_cliente (cliente_id),
  CONSTRAINT fk_usuario_clientes_usuario
    FOREIGN KEY (usuario_id) REFERENCES usuarios (id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_usuario_clientes_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Pestañas visibles por usuario (DELETE + INSERT (usuario_id, tab_index))
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS usuario_tabs (
  usuario_id  INT(10) UNSIGNED    NOT NULL,
  tab_index   TINYINT(3) UNSIGNED NOT NULL,
  PRIMARY KEY (usuario_id, tab_index),
  CONSTRAINT fk_usuario_tabs_usuario
    FOREIGN KEY (usuario_id) REFERENCES usuarios (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Viajes
--   obtener_viajes.php / cambiar_estado_viaje.php / reabrir_viaje.php /
--   importar_viajes.php / api/viajes.php
--   estado: planificado | en_curso | completado | cancelado
--   + papelera (2026-06-01 / 2026-06-02 / 2026-06-12)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS viajes (
  id                        INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id                INT(10) UNSIGNED NOT NULL,
  unidad_id                 INT(10) UNSIGNED NOT NULL,
  folio                     VARCHAR(100)     NOT NULL,
  fecha_inicio              DATE             NOT NULL,
  fecha_fin                 DATE             NULL DEFAULT NULL,
  estado                    ENUM('planificado','en_curso','completado','cancelado') NOT NULL DEFAULT 'planificado',
  notas                     TEXT             NULL DEFAULT NULL,
  created_by_usuario_id     INT(10) UNSIGNED NULL DEFAULT NULL,
  created_at                DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at                DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  eliminado_at              DATETIME         NULL,
  eliminado_por_usuario_id  INT UNSIGNED     NULL,
  eliminado_motivo          VARCHAR(255)     NULL,
  PRIMARY KEY (id),
  KEY idx_viajes_cliente_unidad_folio_fecha (cliente_id, unidad_id, folio, fecha_inicio),
  KEY idx_viajes_unidad (unidad_id),
  KEY idx_viajes_estado (estado),
  KEY idx_viajes_fecha_inicio (fecha_inicio),
  KEY idx_viajes_eliminado (eliminado_at),
  KEY idx_viajes_cliente_vigentes_fecha (cliente_id, eliminado_at, fecha_inicio, fecha_fin),
  CONSTRAINT fk_viajes_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT fk_viajes_unidad
    FOREIGN KEY (unidad_id) REFERENCES unidades (id)
    ON DELETE RESTRICT ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Tramos de viaje
--   estado: pendiente | en_curso | completado | cancelado
--   gps_estado TEXT (2026-06-12), operador_monitoreo (2026-06-26: GEO-01..GEO-06),
--   regreso a origen (2026-06-30), papelera (2026-06-01).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS viaje_tramos (
  id                         INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  viaje_id                   INT(10) UNSIGNED NOT NULL,
  tramo_numero               INT(10) UNSIGNED NOT NULL DEFAULT 1,
  ruta                       VARCHAR(100)     NULL DEFAULT NULL,
  origen                     VARCHAR(255)     NULL DEFAULT NULL,
  lugar_carga                VARCHAR(255)     NULL DEFAULT NULL,
  destino                    VARCHAR(255)     NULL DEFAULT NULL,
  instrucciones              TEXT             NULL DEFAULT NULL,
  operador_monitoreo         VARCHAR(20)      NULL DEFAULT NULL,
  -- programado
  salida_patio               DATETIME         NULL DEFAULT NULL,
  cita_carga                 DATETIME         NULL DEFAULT NULL,
  salida_carga               DATETIME         NULL DEFAULT NULL,
  descarga_programada        DATETIME         NULL DEFAULT NULL,
  -- real
  salida_patio_real          DATETIME         NULL DEFAULT NULL,
  cita_carga_real            DATETIME         NULL DEFAULT NULL,
  salida_carga_real          DATETIME         NULL DEFAULT NULL,
  descarga_real              DATETIME         NULL DEFAULT NULL,
  vacio_real                 DATETIME         NULL DEFAULT NULL,
  requiere_regreso_origen    TINYINT(1)       NOT NULL DEFAULT 0,
  regreso_origen_programado  DATETIME         NULL DEFAULT NULL,
  regreso_origen_real        DATETIME         NULL DEFAULT NULL,
  -- GPS
  gps_estado                 TEXT             NULL DEFAULT NULL,
  gps_timestamp              DATETIME         NULL DEFAULT NULL,
  estado                     ENUM('pendiente','en_curso','completado','cancelado') NOT NULL DEFAULT 'pendiente',
  created_at                 DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at                 DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  eliminado_at               DATETIME         NULL,
  eliminado_por_usuario_id   INT UNSIGNED     NULL,
  eliminado_motivo           VARCHAR(255)     NULL,
  PRIMARY KEY (id),
  KEY idx_viaje_tramos_viaje_numero (viaje_id, tramo_numero),
  KEY idx_viaje_tramos_estado (estado),
  KEY idx_viaje_tramos_eliminado (eliminado_at),
  KEY idx_viaje_tramos_viaje_visibles (viaje_id, eliminado_at, estado, salida_patio),
  CONSTRAINT fk_viaje_tramos_viaje
    FOREIGN KEY (viaje_id) REFERENCES viajes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Incidencias por tramo (2026-06-12_viaje_incidencias.sql)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS viaje_incidencias (
  id          INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  viaje_id    INT(10) UNSIGNED NOT NULL,
  tramo_id    INT(10) UNSIGNED NOT NULL,
  tipo        VARCHAR(120)     NOT NULL,
  severidad   ENUM('alta', 'media', 'baja') NOT NULL DEFAULT 'media',
  fecha       DATETIME         NOT NULL,
  direccion   VARCHAR(255)     NULL DEFAULT NULL,
  notas       TEXT             NULL DEFAULT NULL,
  creado_por  INT(10) UNSIGNED NULL DEFAULT NULL,
  created_at  DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  INDEX idx_viaje_incidencias_viaje (viaje_id),
  INDEX idx_viaje_incidencias_tramo (tramo_id),
  INDEX idx_viaje_incidencias_fecha (fecha),
  CONSTRAINT fk_viaje_incidencias_viaje
    FOREIGN KEY (viaje_id) REFERENCES viajes (id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_viaje_incidencias_tramo
    FOREIGN KEY (tramo_id) REFERENCES viaje_tramos (id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_viaje_incidencias_creado_por
    FOREIGN KEY (creado_por) REFERENCES usuarios (id)
    ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Historial de reaperturas (2026-08-26_reaperturas_viaje.sql)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS viaje_reaperturas (
  id             INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  viaje_id       INT(10) UNSIGNED NOT NULL,
  usuario_id     INT(10) UNSIGNED NULL DEFAULT NULL,
  estado_previo  VARCHAR(30)      NOT NULL,
  motivo         VARCHAR(500)     NOT NULL,
  tramo_ids      LONGTEXT         NOT NULL,
  created_at     DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_viaje_reaperturas_viaje (viaje_id),
  KEY idx_viaje_reaperturas_usuario (usuario_id),
  KEY idx_viaje_reaperturas_created (created_at),
  CONSTRAINT fk_viaje_reaperturas_viaje
    FOREIGN KEY (viaje_id) REFERENCES viajes (id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_viaje_reaperturas_usuario
    FOREIGN KEY (usuario_id) REFERENCES usuarios (id)
    ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Despachos (programacion legacy por tramo; uno por cliente/unidad/folio/fecha/tramo)
--   obtener_viajes.php los une a viaje_tramos por
--     (cliente_id, unidad_id, folio, tramo_numero,
--      fecha_programada = DATE(COALESCE(vt.salida_patio, v.fecha_inicio)))
--   migrar_historico.php: INSERT ... ON DUPLICATE KEY UPDATE -> UNIQUE de 5 columnas
--   api/viajes.php (solicitudes de edicion): d.eliminado_at IS NULL
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS despachos (
  id                       INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id               INT(10) UNSIGNED NOT NULL,
  unidad_id                INT(10) UNSIGNED NOT NULL,
  folio                    VARCHAR(100)     NOT NULL,
  fecha_programada         DATE             NOT NULL,
  tramo_numero             INT(10) UNSIGNED NOT NULL DEFAULT 1,
  ruta                     VARCHAR(100)     NULL DEFAULT NULL,
  origen                   VARCHAR(255)     NULL DEFAULT NULL,
  lugar_carga              VARCHAR(255)     NULL DEFAULT NULL,
  destino                  VARCHAR(255)     NULL DEFAULT NULL,
  instrucciones            TEXT             NULL DEFAULT NULL,
  salida_patio_programada  DATETIME         NULL DEFAULT NULL,
  cita_carga               DATETIME         NULL DEFAULT NULL,
  salida_carga_programada  DATETIME         NULL DEFAULT NULL,
  descarga_programada      DATETIME         NULL DEFAULT NULL,
  source_system            VARCHAR(50)      NULL DEFAULT NULL,
  legacy_key               VARCHAR(500)     NULL DEFAULT NULL,
  created_at               DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at               DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  eliminado_at             DATETIME         NULL DEFAULT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_despachos_cliente_unidad_folio_fecha_tramo
    (cliente_id, unidad_id, folio, fecha_programada, tramo_numero),
  KEY idx_despachos_fecha (fecha_programada),
  KEY idx_despachos_folio (folio),
  KEY idx_despachos_unidad (unidad_id),
  KEY idx_despachos_source (source_system),
  CONSTRAINT fk_despachos_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT fk_despachos_unidad
    FOREIGN KEY (unidad_id) REFERENCES unidades (id)
    ON DELETE RESTRICT ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Lectores asignados a un despacho (obtener_despachos.php)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS despacho_lectores (
  despacho_id  INT(10) UNSIGNED NOT NULL,
  usuario_id   INT(10) UNSIGNED NOT NULL,
  created_at   DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (despacho_id, usuario_id),
  KEY idx_despacho_lectores_usuario (usuario_id),
  CONSTRAINT fk_despacho_lectores_despacho
    FOREIGN KEY (despacho_id) REFERENCES despachos (id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_despacho_lectores_usuario
    FOREIGN KEY (usuario_id) REFERENCES usuarios (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Seguimiento legacy por despacho
--   guardar_seguimiento.php: INSERT ... ON DUPLICATE KEY UPDATE y luego
--     SELECT id ... WHERE despacho_id = ?   o   WHERE folio=? AND unidad=? AND fecha_programada=?
--   actualizar_fecha_programada.php trata (folio, unidad, fecha_programada) como unica.
--   real_vacio (2026-06-11), regreso a origen (2026-06-30).
--   real_salida_unidad / cita_salida_unidad solo los escribe migrar_historico.php.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS seguimiento_despacho (
  id                         INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id                 INT(10) UNSIGNED NULL DEFAULT NULL,
  despacho_id                INT(10) UNSIGNED NULL DEFAULT NULL,
  folio                      VARCHAR(100)     NOT NULL,
  unidad                     VARCHAR(50)      NOT NULL,
  fecha_programada           DATE             NOT NULL,
  operador_monitoreo         VARCHAR(50)      NULL DEFAULT NULL,
  gps_estado                 VARCHAR(255)     NULL DEFAULT NULL,
  gps_timestamp              DATETIME         NULL DEFAULT NULL,
  real_salida_unidad         DATETIME         NULL DEFAULT NULL,
  real_carga                 DATETIME         NULL DEFAULT NULL,
  real_salida                DATETIME         NULL DEFAULT NULL,
  real_descarga              DATETIME         NULL DEFAULT NULL,
  real_vacio                 DATETIME         NULL DEFAULT NULL,
  requiere_regreso_origen    TINYINT(1)       NOT NULL DEFAULT 0,
  regreso_origen_programado  DATETIME         NULL DEFAULT NULL,
  regreso_origen_real        DATETIME         NULL DEFAULT NULL,
  cita_salida_unidad         DATETIME         NULL DEFAULT NULL,
  cita_carga                 DATETIME         NULL DEFAULT NULL,
  cita_salida                DATETIME         NULL DEFAULT NULL,
  cita_descarga              DATETIME         NULL DEFAULT NULL,
  confirmacion_entrega       VARCHAR(255)     NULL DEFAULT NULL,
  estatus                    VARCHAR(100)     NULL DEFAULT NULL,
  estatus_especial           VARCHAR(100)     NULL DEFAULT NULL,
  observaciones              TEXT             NULL DEFAULT NULL,
  created_at                 DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at                 DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_seguimiento_folio_unidad_fecha (folio, unidad, fecha_programada),
  UNIQUE KEY uq_seguimiento_despacho (despacho_id),
  KEY idx_seguimiento_cliente (cliente_id),
  KEY idx_seguimiento_fecha (fecha_programada),
  CONSTRAINT fk_seguimiento_despacho
    FOREIGN KEY (despacho_id) REFERENCES despachos (id)
    ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Incidencias del seguimiento legacy (DELETE + INSERT por seguimiento_id)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS seguimiento_incidencias (
  id              INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  seguimiento_id  INT(10) UNSIGNED NOT NULL,
  tipo            VARCHAR(120)     NOT NULL,
  severidad       VARCHAR(20)      NULL DEFAULT NULL,
  fecha           DATETIME         NULL DEFAULT NULL,
  direccion       VARCHAR(255)     NULL DEFAULT NULL,
  created_at      DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_seguimiento_incidencias_seg (seguimiento_id),
  CONSTRAINT fk_seguimiento_incidencias_seg
    FOREIGN KEY (seguimiento_id) REFERENCES seguimiento_despacho (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Overrides manuales de origen / carga / destino
--   actualizar_origen_destino.php: INSERT ... ON DUPLICATE KEY UPDATE
--   lugar_carga (2026-07-03)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS despacho_origen_destino (
  id                INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  folio             VARCHAR(100)     NOT NULL,
  unidad            VARCHAR(50)      NOT NULL,
  fecha_programada  DATE             NOT NULL,
  origen            VARCHAR(255)     DEFAULT NULL,
  lugar_carga       VARCHAR(255)     DEFAULT NULL,
  destino           VARCHAR(255)     DEFAULT NULL,
  created_at        DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at        DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_origen_destino_folio_unidad_fecha (folio, unidad, fecha_programada),
  KEY idx_origen_destino_fecha (fecha_programada)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Solicitudes de edicion de tramo (2026-07-28_solicitudes_edicion_tramo.sql)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS solicitudes_edicion_tramo (
  id                         INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  despacho_id                INT(10) UNSIGNED NOT NULL,
  cliente_id                 INT(10) UNSIGNED NOT NULL,
  solicitado_por_usuario_id  INT(10) UNSIGNED NULL DEFAULT NULL,
  estado                     ENUM('pendiente', 'en_revision', 'aplicada', 'rechazada', 'cancelada')
                               NOT NULL DEFAULT 'pendiente',
  motivo                     VARCHAR(500)     NOT NULL,
  campos_solicitados         LONGTEXT         NOT NULL,
  valores_actuales           LONGTEXT         NOT NULL,
  valores_aplicados          LONGTEXT         NULL DEFAULT NULL,
  comentario_admin           VARCHAR(500)     NULL DEFAULT NULL,
  revisado_por_usuario_id    INT(10) UNSIGNED NULL DEFAULT NULL,
  created_at                 DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  reviewed_at                DATETIME         NULL DEFAULT NULL,
  applied_at                 DATETIME         NULL DEFAULT NULL,
  cancelled_at               DATETIME         NULL DEFAULT NULL,
  PRIMARY KEY (id),
  INDEX idx_solicitud_edicion_estado_fecha (estado, created_at),
  INDEX idx_solicitud_edicion_cliente (cliente_id),
  INDEX idx_solicitud_edicion_despacho (despacho_id),
  INDEX idx_solicitud_edicion_usuario (solicitado_por_usuario_id),
  CONSTRAINT fk_solicitud_edicion_despacho
    FOREIGN KEY (despacho_id) REFERENCES despachos (id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_solicitud_edicion_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_solicitud_edicion_solicitante
    FOREIGN KEY (solicitado_por_usuario_id) REFERENCES usuarios (id)
    ON DELETE SET NULL ON UPDATE CASCADE,
  CONSTRAINT fk_solicitud_edicion_revisor
    FOREIGN KEY (revisado_por_usuario_id) REFERENCES usuarios (id)
    ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Catalogo de plantillas de ruta (2026-06-02 + 2026-07-09)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS tramos_catalogo (
  id                       INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id               INT(10) UNSIGNED NOT NULL COMMENT 'Cliente propietario (multi-tenant)',
  etiqueta                 VARCHAR(100)     NOT NULL COMMENT 'Identificador visual de la plantilla',
  ruta                     VARCHAR(100)     DEFAULT NULL,
  origen                   VARCHAR(255)     DEFAULT NULL,
  lugar_carga              VARCHAR(255)     DEFAULT NULL,
  destino                  VARCHAR(255)     DEFAULT NULL,
  firma_ruta               VARCHAR(700)     NULL,
  instrucciones            TEXT             DEFAULT NULL,
  duracion_estimada_horas  DECIMAL(5,2)     DEFAULT NULL,
  veces_usada              INT(10) UNSIGNED NOT NULL DEFAULT 0,
  es_favorito              TINYINT(1)       NOT NULL DEFAULT 0,
  activo                   TINYINT(1)       NOT NULL DEFAULT 1 COMMENT 'Soft delete: 1=activo, 0=eliminado',
  created_at               TIMESTAMP        DEFAULT CURRENT_TIMESTAMP,
  updated_at               TIMESTAMP        DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY unique_etiqueta_cliente (cliente_id, etiqueta),
  UNIQUE KEY unique_tramos_catalogo_firma (cliente_id, firma_ruta),
  INDEX idx_cliente_activo (cliente_id, activo),
  INDEX idx_etiqueta (etiqueta),
  CONSTRAINT fk_tramos_catalogo_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
COMMENT='Catálogo de plantillas de ruta reutilizables por cliente';

-- ----------------------------------------------------------------------------
-- Importacion Excel (2026-07-09_importacion_excel_admin.sql)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS import_plantillas_excel (
  id                     INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id             INT(10) UNSIGNED NOT NULL,
  nombre                 VARCHAR(120)     NOT NULL DEFAULT 'Plantilla principal',
  mapeo_json             JSON             NOT NULL,
  encabezados_json       JSON             NULL,
  activo                 TINYINT(1)       NOT NULL DEFAULT 1,
  created_by_usuario_id  INT(10) UNSIGNED NULL,
  created_at             TIMESTAMP        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at             TIMESTAMP        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY unique_import_plantilla_cliente_nombre (cliente_id, nombre),
  KEY idx_import_plantillas_cliente_activo (cliente_id, activo),
  CONSTRAINT fk_import_plantillas_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS import_lotes (
  id                INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id        INT(10) UNSIGNED NOT NULL,
  plantilla_id      INT(10) UNSIGNED NULL,
  usuario_id        INT(10) UNSIGNED NULL,
  archivo_nombre    VARCHAR(255)     NULL,
  hoja_nombre       VARCHAR(120)     NULL,
  total_filas       INT(10) UNSIGNED NOT NULL DEFAULT 0,
  filas_validas     INT(10) UNSIGNED NOT NULL DEFAULT 0,
  filas_error       INT(10) UNSIGNED NOT NULL DEFAULT 0,
  filas_duplicadas  INT(10) UNSIGNED NOT NULL DEFAULT 0,
  viajes_creados    INT(10) UNSIGNED NOT NULL DEFAULT 0,
  tramos_creados    INT(10) UNSIGNED NOT NULL DEFAULT 0,
  estado            VARCHAR(30)      NOT NULL DEFAULT 'preview',
  resumen_json      JSON             NULL,
  created_at        TIMESTAMP        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_import_lotes_cliente_fecha (cliente_id, created_at),
  KEY idx_import_lotes_usuario (usuario_id),
  CONSTRAINT fk_import_lotes_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS import_lote_errores (
  id              INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  lote_id         INT(10) UNSIGNED NOT NULL,
  fila            INT(10) UNSIGNED NOT NULL DEFAULT 0,
  campo           VARCHAR(80)      NULL,
  mensaje         VARCHAR(255)     NOT NULL,
  valor_original  TEXT             NULL,
  severidad       VARCHAR(20)      NOT NULL DEFAULT 'error',
  created_at      TIMESTAMP        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_import_lote_errores_lote (lote_id),
  CONSTRAINT fk_import_lote_errores_lote
    FOREIGN KEY (lote_id) REFERENCES import_lotes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Informes guardados (src/informe/*)
--   Upsert manual por (fecha_despacho, cliente_id[, created_by_usuario_id]).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS informes_guardados (
  id                     INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id             INT(10) UNSIGNED NULL DEFAULT NULL,
  created_by_usuario_id  INT(10) UNSIGNED NULL DEFAULT NULL,
  titulo                 VARCHAR(255)     NOT NULL,
  fecha_creacion         DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  fecha_despacho         DATE             NOT NULL,
  total_despachos        INT(10)          NOT NULL DEFAULT 0,
  a_tiempo               INT(10)          NOT NULL DEFAULT 0,
  con_retraso            INT(10)          NOT NULL DEFAULT 0,
  en_ruta                INT(10)          NOT NULL DEFAULT 0,
  programados            INT(10)          NOT NULL DEFAULT 0,
  total_incidencias      INT(10)          NOT NULL DEFAULT 0,
  datos_informe          LONGTEXT         NULL,
  operador_monitoreo     VARCHAR(100)     NULL DEFAULT NULL,
  PRIMARY KEY (id),
  KEY idx_informes_fecha_cliente (fecha_despacho, cliente_id),
  KEY idx_informes_created_by (created_by_usuario_id),
  KEY idx_informes_fecha_creacion (fecha_creacion)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Directorio de monitoreo por cliente (contactos/obtener_directorio_monitoreo.php)
--   telefonos / correos: texto separado por , ; | / o salto de linea.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS directorio_monitoreo (
  id             INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id     INT(10) UNSIGNED NOT NULL,
  nombre         VARCHAR(150)     NOT NULL,
  cargo          VARCHAR(150)     NULL DEFAULT NULL,
  area           VARCHAR(150)     NULL DEFAULT NULL,
  prioridad      VARCHAR(30)      NULL DEFAULT 'Normal',
  telefonos      TEXT             NULL DEFAULT NULL,
  correos        TEXT             NULL DEFAULT NULL,
  acciones       TEXT             NULL DEFAULT NULL,
  observaciones  TEXT             NULL DEFAULT NULL,
  activo         TINYINT(1)       NOT NULL DEFAULT 1,
  created_at     DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at     DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_directorio_cliente_activo (cliente_id, activo),
  CONSTRAINT fk_directorio_monitoreo_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes (id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Contactos (solo se referencia co.cliente_id en limpiar_clientes_orfanos.php;
-- el resto de columnas es una suposicion razonable).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS contactos (
  id          INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  cliente_id  INT(10) UNSIGNED NULL DEFAULT NULL,
  nombre      VARCHAR(150)     NULL DEFAULT NULL,
  cargo       VARCHAR(150)     NULL DEFAULT NULL,
  telefono    VARCHAR(100)     NULL DEFAULT NULL,
  correo      VARCHAR(190)     NULL DEFAULT NULL,
  notas       TEXT             NULL DEFAULT NULL,
  activo      TINYINT(1)       NOT NULL DEFAULT 1,
  created_at  DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_contactos_cliente (cliente_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Numeros de emergencia por estado/municipio (contactos/obtener_numeros_emergencia.php)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS numeros_emergencia_estado (
  id         INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  estado     VARCHAR(100)     NULL DEFAULT NULL,
  municipio  VARCHAR(150)     NULL DEFAULT NULL,
  numero     VARCHAR(50)      NULL DEFAULT NULL,
  PRIMARY KEY (id),
  KEY idx_numeros_emergencia_estado (estado, municipio)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Mapa de migracion historica Google Sheets -> MySQL (migrar_historico.php)
--   INSERT ... ON DUPLICATE KEY UPDATE source_cliente, target_id
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS migration_map (
  id              INT(10) UNSIGNED NOT NULL AUTO_INCREMENT,
  source_system   VARCHAR(50)      NOT NULL,
  source_cliente  VARCHAR(150)     NULL DEFAULT NULL,
  source_entity   VARCHAR(50)      NOT NULL,
  source_key      VARCHAR(500)     NOT NULL,
  target_table    VARCHAR(64)      NOT NULL,
  target_id       INT(10) UNSIGNED NOT NULL,
  created_at      DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at      DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_migration_map_source (source_system, source_entity, source_key),
  KEY idx_migration_map_target (target_table, target_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Notificaciones de planificación (2026-12-09_paginacion_notificaciones.sql)
--   src/notificaciones/*: detección de viajes registrados por clientes.
-- ----------------------------------------------------------------------------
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

SET FOREIGN_KEY_CHECKS = 1;
