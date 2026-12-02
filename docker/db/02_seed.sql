-- ============================================================================
-- Bitacora - datos de prueba para desarrollo local
--
-- Credenciales (login: POST src/usuarios/login.php {"username": email, "password": ...}):
--   admin@bitacora.local   / admin123   role=admin   (ve todos los clientes, tabs 0-7)
--   editor@bitacora.local  / editor123  role=editor  (OJO: login.php y session.php RECHAZAN
--                                                     el rol editor con 403; solo sirve para
--                                                     probar /api/viajes.php con un JWT propio)
--   lector@bitacora.local  / lector123  role=lector  (solo lectura, clientes 1 y 2)
--
-- Hashes bcrypt ($2y$, cost 10) compatibles con password_verify() de PHP.
--
-- Fechas relativas a CURDATE() para que los datos "de hoy" sigan siendo de hoy
-- cuando se inicialice el contenedor.
-- ============================================================================

SET NAMES utf8mb4;

SET @hoy    = CURDATE();
SET @ayer   = CURDATE() - INTERVAL 1 DAY;
SET @hace2  = CURDATE() - INTERVAL 2 DAY;
SET @hace3  = CURDATE() - INTERVAL 3 DAY;
SET @manana = CURDATE() + INTERVAL 1 DAY;
SET @pasado = CURDATE() + INTERVAL 2 DAY;

-- ── Clientes ────────────────────────────────────────────────────────────────
INSERT INTO clientes (id, nombre, slug, activo) VALUES
  (1, 'Transportes del Norte', 'transportes-del-norte', 1),
  (2, 'Logística Bajío',       'logistica-bajio',       1);

-- ── Unidades ────────────────────────────────────────────────────────────────
INSERT INTO unidades (id, cliente_id, economico, placas, operador, telefonos, equipos, activo) VALUES
  (1, 1, 'TN-101', 'QRT1012', 'Juan Pérez Martínez',   '4421234567',            'GPS-88910', 1),
  (2, 1, 'TN-102', 'QRT1023', 'Luis Hernández Soto',   '4427654321, 4421112233', 'GPS-88911', 1),
  (3, 2, 'LB-201', 'GTO2015', 'Carlos Ramírez Vega',   '4775550101',            'GPS-77120', 1);

-- ── Usuarios ────────────────────────────────────────────────────────────────
INSERT INTO usuarios (id, email, password_hash, nombre, role, activo) VALUES
  (1, 'admin@bitacora.local',  '$2y$10$8zeJRnJM3yX3w6epTxDK.OYCPXk4B255BxQZqBk.EnsnEjhUKvG3S', 'Administrador', 'admin',  1),
  (2, 'editor@bitacora.local', '$2y$10$bk.SfzFa.C.E4NXRlX/Xr.d0s4EjVa21gxoa5ws5sqUT0rPCqjdFy', 'Editor Monitoreo', 'editor', 1),
  (3, 'lector@bitacora.local', '$2y$10$HclfkJGb85bDe2CfN3hl0.X0O2ZwIfKejCmirmnKaFPBYJSC.zZTC', 'Lector Cliente', 'lector', 1);

INSERT INTO usuario_tabs (usuario_id, tab_index) VALUES
  (1, 0), (1, 1), (1, 2), (1, 3), (1, 4), (1, 5), (1, 6), (1, 7),
  (2, 0), (2, 1), (2, 2), (2, 3), (2, 4);
-- El lector no necesita filas: login.php le asigna tabs por defecto [0..4].

INSERT INTO usuario_clientes (usuario_id, cliente_id) VALUES
  (2, 1),
  (3, 1),
  (3, 2);

-- ── Viajes ──────────────────────────────────────────────────────────────────
-- 1: planificado  | 2: en_curso (tramos mixtos) | 3: completado
-- 4: cancelado con sus 4 tramos completados  <-- reproduce el bug (viaje gris sin "Reabrir")
INSERT INTO viajes (id, cliente_id, unidad_id, folio, fecha_inicio, fecha_fin, estado, notas, created_by_usuario_id) VALUES
  (1, 1, 1, 'TN-0101', @manana, @pasado, 'planificado', 'Viaje redondo QRO-MTY-QRO', 1),
  (2, 1, 2, 'TN-0102', @hoy,    @hoy,    'en_curso',    'Reparto local en tres tramos', 1),
  (3, 2, 3, 'LB-0201', @hace2,  @hace2,  'completado',  NULL, 1),
  (4, 1, 1, 'TN-0099', @hace3,  @hace2,  'cancelado',   'Cancelado por error tras completarse (caso bug)', 1);

-- ── Tramos ──────────────────────────────────────────────────────────────────
INSERT INTO viaje_tramos
  (id, viaje_id, tramo_numero, ruta, origen, lugar_carga, destino, instrucciones, operador_monitoreo,
   salida_patio, cita_carga, salida_carga, descarga_programada,
   salida_patio_real, cita_carga_real, salida_carga_real, descarga_real, vacio_real,
   requiere_regreso_origen, regreso_origen_programado, regreso_origen_real,
   gps_estado, gps_timestamp, estado)
VALUES
  -- Viaje 1 (planificado)
  (1, 1, 1, 'QRO-MTY', 'Patio Querétaro', 'Parque Industrial Benito Juárez, Qro', 'CEDIS Monterrey',
   'Cargar 22 tarimas. Sellos en caja.', NULL,
   TIMESTAMP(@manana, '06:00:00'), TIMESTAMP(@manana, '08:00:00'), TIMESTAMP(@manana, '10:00:00'), TIMESTAMP(@manana, '20:00:00'),
   NULL, NULL, NULL, NULL, NULL,
   0, NULL, NULL, NULL, NULL, 'pendiente'),
  (2, 1, 2, 'MTY-QRO', 'CEDIS Monterrey', 'CEDIS Monterrey', 'Patio Querétaro',
   'Retorno con tarimas vacías.', NULL,
   TIMESTAMP(@manana, '22:00:00'), TIMESTAMP(@manana, '22:30:00'), TIMESTAMP(@manana, '23:30:00'), TIMESTAMP(@pasado, '10:00:00'),
   NULL, NULL, NULL, NULL, NULL,
   1, TIMESTAMP(@pasado, '11:00:00'), NULL, NULL, NULL, 'pendiente'),

  -- Viaje 2 (en_curso): completado / en_curso / pendiente
  (3, 2, 1, 'QRO-CEL', 'Patio Querétaro', 'Almacén El Marqués', 'Bodega Celaya',
   NULL, 'GEO-01',
   TIMESTAMP(@hoy, '05:00:00'), TIMESTAMP(@hoy, '06:30:00'), TIMESTAMP(@hoy, '08:00:00'), TIMESTAMP(@hoy, '11:00:00'),
   TIMESTAMP(@hoy, '05:05:00'), TIMESTAMP(@hoy, '06:40:00'), TIMESTAMP(@hoy, '08:10:00'), TIMESTAMP(@hoy, '10:55:00'), TIMESTAMP(@hoy, '11:40:00'),
   0, NULL, NULL, NULL, NULL, 'completado'),
  (4, 2, 2, 'CEL-IRA', 'Bodega Celaya', 'Bodega Celaya', 'Centro de Distribución Irapuato',
   'Entregar en andén 4.', 'GEO-01',
   TIMESTAMP(@hoy, '12:00:00'), TIMESTAMP(@hoy, '13:00:00'), TIMESTAMP(@hoy, '14:00:00'), TIMESTAMP(@hoy, '18:00:00'),
   TIMESTAMP(@hoy, '12:10:00'), TIMESTAMP(@hoy, '13:05:00'), NULL, NULL, NULL,
   0, NULL, NULL, NULL, NULL, 'en_curso'),
  (5, 2, 3, 'IRA-QRO', 'Centro de Distribución Irapuato', 'Centro de Distribución Irapuato', 'Patio Querétaro',
   NULL, NULL,
   TIMESTAMP(@hoy, '19:00:00'), TIMESTAMP(@hoy, '19:30:00'), TIMESTAMP(@hoy, '20:00:00'), TIMESTAMP(@hoy, '23:00:00'),
   NULL, NULL, NULL, NULL, NULL,
   0, NULL, NULL, NULL, NULL, 'pendiente'),

  -- Viaje 3 (completado)
  (6, 3, 1, 'LEO-AGS', 'Patio León', 'Planta Silao', 'Almacén Aguascalientes',
   NULL, 'GEO-02',
   TIMESTAMP(@hace2, '06:00:00'), TIMESTAMP(@hace2, '07:00:00'), TIMESTAMP(@hace2, '08:30:00'), TIMESTAMP(@hace2, '12:00:00'),
   TIMESTAMP(@hace2, '06:00:00'), TIMESTAMP(@hace2, '07:10:00'), TIMESTAMP(@hace2, '08:45:00'), TIMESTAMP(@hace2, '12:20:00'), TIMESTAMP(@hace2, '13:00:00'),
   0, NULL, NULL, NULL, NULL, 'completado'),
  (7, 3, 2, 'AGS-LEO', 'Almacén Aguascalientes', 'Almacén Aguascalientes', 'Patio León',
   NULL, 'GEO-02',
   TIMESTAMP(@hace2, '14:00:00'), TIMESTAMP(@hace2, '14:30:00'), TIMESTAMP(@hace2, '15:00:00'), TIMESTAMP(@hace2, '18:00:00'),
   TIMESTAMP(@hace2, '14:05:00'), TIMESTAMP(@hace2, '14:35:00'), TIMESTAMP(@hace2, '15:10:00'), TIMESTAMP(@hace2, '17:50:00'), TIMESTAMP(@hace2, '18:20:00'),
   0, NULL, NULL, NULL, NULL, 'completado'),

  -- Viaje 4 (cancelado) con TODOS sus tramos completados -> bug a reproducir
  (8, 4, 1, 'QRO-SLP', 'Patio Querétaro', 'Planta San Juan del Río', 'Almacén San Luis Potosí',
   NULL, 'GEO-03',
   TIMESTAMP(@hace3, '05:00:00'), TIMESTAMP(@hace3, '06:30:00'), TIMESTAMP(@hace3, '08:00:00'), TIMESTAMP(@hace3, '12:00:00'),
   TIMESTAMP(@hace3, '05:00:00'), TIMESTAMP(@hace3, '06:35:00'), TIMESTAMP(@hace3, '08:05:00'), TIMESTAMP(@hace3, '11:50:00'), TIMESTAMP(@hace3, '12:30:00'),
   0, NULL, NULL, NULL, NULL, 'completado'),
  (9, 4, 2, 'SLP-ZAC', 'Almacén San Luis Potosí', 'Almacén San Luis Potosí', 'Bodega Zacatecas',
   NULL, 'GEO-03',
   TIMESTAMP(@hace3, '14:00:00'), TIMESTAMP(@hace3, '14:30:00'), TIMESTAMP(@hace3, '15:00:00'), TIMESTAMP(@hace3, '19:00:00'),
   TIMESTAMP(@hace3, '14:00:00'), TIMESTAMP(@hace3, '14:40:00'), TIMESTAMP(@hace3, '15:20:00'), TIMESTAMP(@hace3, '19:10:00'), TIMESTAMP(@hace3, '19:45:00'),
   0, NULL, NULL, NULL, NULL, 'completado'),
  (10, 4, 3, 'ZAC-AGS', 'Bodega Zacatecas', 'Bodega Zacatecas', 'Almacén Aguascalientes',
   NULL, 'GEO-03',
   TIMESTAMP(@hace2, '06:00:00'), TIMESTAMP(@hace2, '06:30:00'), TIMESTAMP(@hace2, '07:00:00'), TIMESTAMP(@hace2, '10:00:00'),
   TIMESTAMP(@hace2, '06:10:00'), TIMESTAMP(@hace2, '06:35:00'), TIMESTAMP(@hace2, '07:05:00'), TIMESTAMP(@hace2, '09:55:00'), TIMESTAMP(@hace2, '10:30:00'),
   0, NULL, NULL, NULL, NULL, 'completado'),
  (11, 4, 4, 'AGS-QRO', 'Almacén Aguascalientes', 'Almacén Aguascalientes', 'Patio Querétaro',
   NULL, 'GEO-03',
   TIMESTAMP(@hace2, '12:00:00'), TIMESTAMP(@hace2, '12:30:00'), TIMESTAMP(@hace2, '13:00:00'), TIMESTAMP(@hace2, '17:00:00'),
   TIMESTAMP(@hace2, '12:00:00'), TIMESTAMP(@hace2, '12:30:00'), TIMESTAMP(@hace2, '13:10:00'), TIMESTAMP(@hace2, '17:05:00'), TIMESTAMP(@hace2, '17:30:00'),
   0, NULL, NULL, NULL, NULL, 'completado');

-- ── Despachos ───────────────────────────────────────────────────────────────
-- Uno por tramo, con las mismas llaves que usa obtener_viajes.php para el
-- LEFT JOIN (cliente, unidad, folio, tramo_numero, fecha = DATE(salida_patio)),
-- asi cada tramo trae su despacho_id (necesario para seguimiento y solicitudes).
INSERT INTO despachos
  (id, cliente_id, unidad_id, folio, fecha_programada, tramo_numero, ruta, origen, lugar_carga, destino,
   instrucciones, salida_patio_programada, cita_carga, salida_carga_programada, descarga_programada, source_system)
SELECT vt.id, v.cliente_id, v.unidad_id, v.folio,
       DATE(COALESCE(vt.salida_patio, v.fecha_inicio)), vt.tramo_numero,
       vt.ruta, vt.origen, vt.lugar_carga, vt.destino, vt.instrucciones,
       vt.salida_patio, vt.cita_carga, vt.salida_carga, vt.descarga_programada, 'seed'
  FROM viaje_tramos vt
  INNER JOIN viajes v ON v.id = vt.viaje_id
 ORDER BY vt.id;

-- Lector asignado a un despacho (obtener_despachos.php -> lector_emails)
INSERT INTO despacho_lectores (despacho_id, usuario_id) VALUES (3, 3), (4, 3);

-- ── Seguimiento legacy del primer tramo del viaje en curso ──────────────────
INSERT INTO seguimiento_despacho
  (id, cliente_id, despacho_id, folio, unidad, fecha_programada, operador_monitoreo,
   real_carga, real_salida, real_descarga, real_vacio,
   cita_carga, cita_salida, cita_descarga, confirmacion_entrega, estatus, observaciones)
VALUES
  (1, 1, 3, 'TN-0102', 'TN-102', @hoy, 'GEO-01',
   TIMESTAMP(@hoy, '06:40:00'), TIMESTAMP(@hoy, '08:10:00'), TIMESTAMP(@hoy, '10:55:00'), TIMESTAMP(@hoy, '11:40:00'),
   TIMESTAMP(@hoy, '06:30:00'), TIMESTAMP(@hoy, '08:00:00'), TIMESTAMP(@hoy, '11:00:00'),
   'Recibido por almacén', 'Despacho realizado', 'Sin novedades');

-- ── Incidencias ─────────────────────────────────────────────────────────────
INSERT INTO viaje_incidencias (viaje_id, tramo_id, tipo, severidad, fecha, direccion, notas, creado_por) VALUES
  (2, 4, 'Tráfico intenso', 'media', TIMESTAMP(@hoy, '12:40:00'), 'Carr. 45 km 32, Celaya, Gto.', 'Retraso estimado 20 min', 1);

-- ── Catalogo de rutas (marca la ruta QRO-MTY como frecuente y favorita) ─────
INSERT INTO tramos_catalogo (cliente_id, etiqueta, ruta, origen, lugar_carga, destino, firma_ruta, veces_usada, es_favorito, activo)
SELECT 1, 'QRO-MTY', vt.ruta, vt.origen, vt.lugar_carga, vt.destino,
       LOWER(CONCAT(TRIM(vt.origen), '|', TRIM(vt.lugar_carga), '|', TRIM(vt.destino))),
       6, 1, 1
  FROM viaje_tramos vt WHERE vt.id = 1;

-- ── Directorio de monitoreo y numeros de emergencia ─────────────────────────
INSERT INTO directorio_monitoreo (cliente_id, nombre, cargo, area, prioridad, telefonos, correos, acciones, observaciones) VALUES
  (1, 'Ana López',      'Coordinadora de tráfico', 'Operaciones', 'Alta',   '4421000001, 4421000002', 'trafico@example.com', 'Avisar retrasos > 30 min', NULL),
  (2, 'Roberto García', 'Jefe de almacén',         'Almacén',     'Normal', '4775000003',             'almacen@example.com', 'Confirmar arribos',        NULL);

INSERT INTO numeros_emergencia_estado (estado, municipio, numero) VALUES
  ('Querétaro',  'Querétaro',  '911'),
  ('Guanajuato', 'Celaya',     '911'),
  ('Nuevo León', 'Monterrey',  '911');
