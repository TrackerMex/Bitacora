<?php

// Notificaciones "planificación registrada".
//
// Los viajes los inserta el Planificador de Flotas (otra app, misma BD), así
// que la Bitácora detecta los nuevos leyendo `viajes` por id, sin triggers:
// un fallo aquí nunca puede bloquear un INSERT del Planificador.
//
// Tablas: src/migracion/2026-12-09_paginacion_notificaciones.sql

const NOTIF_TIPO_PLANIFICACION = "planificacion_registrada";
const NOTIF_BASELINE_CLAVE = "planificacion_baseline_viaje_id";
// Viajes recientes que se vuelven a revisar en cada pasada: cubre INSERTs que
// confirmaron su transacción después de otros con id mayor.
const NOTIF_MARGEN_REVISION = 500;
const NOTIF_LOTE_MAX = 2000;
const NOTIF_VENTANA_DIAS = 14;
const NOTIF_LISTA_MAX = 30;

function notif_query_all($conn, $sql, $types = "", $params = [])
{
    $stmt = $conn->prepare($sql);
    if (!$stmt) {
        throw new Exception("Error preparando notificaciones: " . $conn->error, 500);
    }
    if ($types !== "") {
        $stmt->bind_param($types, ...$params);
    }
    if (!$stmt->execute()) {
        throw new Exception("Error consultando notificaciones: " . $stmt->error, 500);
    }
    $res = $stmt->get_result();
    $rows = $res ? $res->fetch_all(MYSQLI_ASSOC) : [];
    $stmt->close();
    return $rows;
}

function notif_exec($conn, $sql, $types = "", $params = [])
{
    $stmt = $conn->prepare($sql);
    if (!$stmt) {
        throw new Exception("Error preparando notificaciones: " . $conn->error, 500);
    }
    if ($types !== "") {
        $stmt->bind_param($types, ...$params);
    }
    if (!$stmt->execute()) {
        throw new Exception("Error guardando notificaciones: " . $stmt->error, 500);
    }
    $stmt->close();
}

// Agrupa los viajes nuevos en lotes (cliente + usuario + día). Idempotente y
// serializado con GET_LOCK: si otra petición ya está detectando, no espera.
function notif_detectar_planificaciones($conn)
{
    $lock = $conn->query("SELECT GET_LOCK('bitacora_notif_planificacion', 0) AS ok");
    if (!$lock || (int) ($lock->fetch_assoc()["ok"] ?? 0) !== 1) {
        return 0;
    }

    try {
        // Si la migración no dejó línea base, se toma el último viaje actual
        // para no notificar el histórico.
        notif_exec(
            $conn,
            "INSERT IGNORE INTO notificaciones_estado (clave, valor)
             SELECT ?, COALESCE(MAX(id), 0) FROM viajes",
            "s",
            [NOTIF_BASELINE_CLAVE],
        );
        $baseline = (int) (notif_query_all(
            $conn,
            "SELECT valor FROM notificaciones_estado WHERE clave = ?",
            "s",
            [NOTIF_BASELINE_CLAVE],
        )[0]["valor"] ?? 0);
        $procesado = (int) (notif_query_all(
            $conn,
            "SELECT COALESCE(MAX(viaje_id), 0) AS ultimo FROM notificacion_viajes",
        )[0]["ultimo"] ?? 0);
        $desde_id = max($baseline, $procesado - NOTIF_MARGEN_REVISION);

        // Viajes registrados por clientes (no por admins de Tracker), aún sin
        // notificar. El anti-join usa la PK de notificacion_viajes.
        // created_at puede venir adelantado 6 h (UTC) desde el Planificador:
        // mismo ajuste que obtener_viajes.php.
        $candidatos = notif_query_all(
            $conn,
            "SELECT v.id,
                    v.cliente_id,
                    COALESCE(v.created_by_usuario_id, 0) AS creador_usuario_id,
                    v.fecha_inicio,
                    COALESCE(v.fecha_fin, v.fecha_inicio) AS fecha_fin,
                    LEAST(
                      CASE
                        WHEN v.created_at > DATE_ADD(NOW(), INTERVAL 2 MINUTE)
                        THEN DATE_SUB(v.created_at, INTERVAL 6 HOUR)
                        ELSE v.created_at
                      END,
                      NOW()
                    ) AS registrado_at
               FROM viajes v
              INNER JOIN clientes c ON c.id = v.cliente_id AND c.activo = 1
               LEFT JOIN usuarios cu ON cu.id = v.created_by_usuario_id
               LEFT JOIN notificacion_viajes nv ON nv.viaje_id = v.id
              WHERE v.id > ?
                AND v.eliminado_at IS NULL
                AND nv.viaje_id IS NULL
                AND (cu.id IS NULL OR cu.role <> 'admin')
              ORDER BY v.id
              LIMIT " . NOTIF_LOTE_MAX,
            "i",
            [$desde_id],
        );
        if (count($candidatos) === 0) {
            return 0;
        }

        $lotes = [];
        foreach ($candidatos as $v) {
            $lote_fecha = substr((string) $v["registrado_at"], 0, 10);
            $clave = $v["cliente_id"] . "|" . $v["creador_usuario_id"] . "|" . $lote_fecha;
            if (!isset($lotes[$clave])) {
                $lotes[$clave] = [
                    "cliente_id" => (int) $v["cliente_id"],
                    "creador_usuario_id" => (int) $v["creador_usuario_id"],
                    "lote_fecha" => $lote_fecha,
                    "desde" => $v["fecha_inicio"],
                    "hasta" => $v["fecha_fin"],
                    "registrado_at" => $v["registrado_at"],
                    "ultimo_viaje_id" => 0,
                    "viaje_ids" => [],
                ];
            }
            $l = &$lotes[$clave];
            $l["desde"] = min($l["desde"], $v["fecha_inicio"]);
            $l["hasta"] = max($l["hasta"], $v["fecha_fin"]);
            $l["registrado_at"] = max($l["registrado_at"], $v["registrado_at"]);
            $l["ultimo_viaje_id"] = max($l["ultimo_viaje_id"], (int) $v["id"]);
            $l["viaje_ids"][] = (int) $v["id"];
            unset($l);
        }

        $conn->begin_transaction();
        try {
            foreach ($lotes as $l) {
                notif_exec(
                    $conn,
                    "INSERT INTO notificaciones
                        (tipo, cliente_id, creador_usuario_id, lote_fecha, total_viajes,
                         fecha_viaje_desde, fecha_viaje_hasta, ultimo_viaje_id, registrado_at)
                     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                     ON DUPLICATE KEY UPDATE
                        id = LAST_INSERT_ID(id),
                        total_viajes = total_viajes + VALUES(total_viajes),
                        fecha_viaje_desde = LEAST(fecha_viaje_desde, VALUES(fecha_viaje_desde)),
                        fecha_viaje_hasta = GREATEST(fecha_viaje_hasta, VALUES(fecha_viaje_hasta)),
                        ultimo_viaje_id = GREATEST(ultimo_viaje_id, VALUES(ultimo_viaje_id)),
                        registrado_at = GREATEST(registrado_at, VALUES(registrado_at))",
                    "siisissis",
                    [
                        NOTIF_TIPO_PLANIFICACION,
                        $l["cliente_id"],
                        $l["creador_usuario_id"],
                        $l["lote_fecha"],
                        count($l["viaje_ids"]),
                        $l["desde"],
                        $l["hasta"],
                        $l["ultimo_viaje_id"],
                        $l["registrado_at"],
                    ],
                );
                $notificacion_id = (int) $conn->insert_id;

                $ph = implode(",", array_fill(0, count($l["viaje_ids"]), "(?, ?)"));
                $params = [];
                foreach ($l["viaje_ids"] as $vid) {
                    $params[] = $vid;
                    $params[] = $notificacion_id;
                }
                notif_exec(
                    $conn,
                    "INSERT INTO notificacion_viajes (viaje_id, notificacion_id) VALUES $ph",
                    str_repeat("ii", count($l["viaje_ids"])),
                    $params,
                );
            }
            $conn->commit();
        } catch (Exception $e) {
            $conn->rollback();
            throw $e;
        }

        return count($candidatos);
    } finally {
        $conn->query("SELECT RELEASE_LOCK('bitacora_notif_planificacion')");
    }
}

function notif_listar_planificaciones($conn, $usuario_id)
{
    $filas = notif_query_all(
        $conn,
        "SELECT n.id,
                n.cliente_id,
                c.nombre AS cliente,
                n.creador_usuario_id,
                cu.nombre AS creador_nombre,
                cu.email AS creador_email,
                n.lote_fecha,
                n.total_viajes,
                n.fecha_viaje_desde,
                n.fecha_viaje_hasta,
                n.registrado_at,
                COALESCE(nl.viajes_leidos, 0) AS viajes_leidos
           FROM notificaciones n
          INNER JOIN clientes c ON c.id = n.cliente_id
           LEFT JOIN usuarios cu ON cu.id = n.creador_usuario_id
           LEFT JOIN notificacion_lecturas nl
             ON nl.notificacion_id = n.id AND nl.usuario_id = ?
          WHERE n.tipo = ?
            AND n.registrado_at >= NOW() - INTERVAL " . NOTIF_VENTANA_DIAS . " DAY
          ORDER BY n.registrado_at DESC, n.id DESC
          LIMIT " . NOTIF_LISTA_MAX,
        "is",
        [$usuario_id, NOTIF_TIPO_PLANIFICACION],
    );

    $items = array_map(function ($r) {
        $total = (int) $r["total_viajes"];
        $nuevos = max($total - (int) $r["viajes_leidos"], 0);
        $creador = trim((string) ($r["creador_nombre"] ?? ""));
        if ($creador === "") {
            $creador = trim((string) ($r["creador_email"] ?? ""));
        }
        return [
            "id" => (int) $r["id"],
            "cliente_id" => (int) $r["cliente_id"],
            "cliente" => (string) $r["cliente"],
            "creador" => $creador !== "" ? $creador : null,
            "lote_fecha" => (string) $r["lote_fecha"],
            "total_viajes" => $total,
            "viajes_nuevos" => $nuevos,
            "leida" => $nuevos === 0,
            "fecha_viaje_desde" => $r["fecha_viaje_desde"],
            "fecha_viaje_hasta" => $r["fecha_viaje_hasta"],
            "registrado_at" => (string) $r["registrado_at"],
        ];
    }, $filas);

    // El contador cubre toda la ventana, no solo los elementos listados.
    $no_leidas = (int) (notif_query_all(
        $conn,
        "SELECT COUNT(*) AS total
           FROM notificaciones n
           LEFT JOIN notificacion_lecturas nl
             ON nl.notificacion_id = n.id AND nl.usuario_id = ?
          WHERE n.tipo = ?
            AND n.registrado_at >= NOW() - INTERVAL " . NOTIF_VENTANA_DIAS . " DAY
            AND n.total_viajes > COALESCE(nl.viajes_leidos, 0)",
        "is",
        [$usuario_id, NOTIF_TIPO_PLANIFICACION],
    )[0]["total"] ?? 0);

    return ["items" => $items, "no_leidas" => $no_leidas];
}

// Marca como leídas las notificaciones indicadas, o todas las de la ventana
// si $notificacion_ids viene vacío. Guarda cuántos viajes tenía cada lote al
// leerlo.
function notif_marcar_leidas($conn, $usuario_id, $notificacion_ids = [])
{
    $ids = array_values(array_unique(array_filter(array_map("intval", $notificacion_ids), function ($id) {
        return $id > 0;
    })));
    $params = [$usuario_id, NOTIF_TIPO_PLANIFICACION];
    if (count($ids) > 0) {
        $filtro = "n.id IN (" . implode(",", array_fill(0, count($ids), "?")) . ")";
        $params = array_merge($params, $ids);
    } else {
        $filtro = "n.registrado_at >= NOW() - INTERVAL " . NOTIF_VENTANA_DIAS . " DAY";
    }
    $types = "is" . str_repeat("i", count($ids));
    notif_exec(
        $conn,
        "INSERT INTO notificacion_lecturas (usuario_id, notificacion_id, viajes_leidos)
         SELECT ?, n.id, n.total_viajes
           FROM notificaciones n
          WHERE n.tipo = ? AND $filtro
         ON DUPLICATE KEY UPDATE
            viajes_leidos = VALUES(viajes_leidos),
            leida_at = NOW()",
        $types,
        $params,
    );
}
