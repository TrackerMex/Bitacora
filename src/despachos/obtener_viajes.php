<?php

error_reporting(0);
ini_set("display_errors", 0);
ini_set("memory_limit", "256M");
ini_set("max_execution_time", 30);

header("Content-Type: application/json; charset=utf-8");
header("Access-Control-Allow-Origin: *");
header("Access-Control-Allow-Methods: GET, OPTIONS");
header("Access-Control-Allow-Headers: Content-Type, Authorization");
header("Cache-Control: no-store, no-cache, must-revalidate, max-age=0");
header("Pragma: no-cache");
header("Expires: 0");

if ($_SERVER["REQUEST_METHOD"] === "OPTIONS") {
    http_response_code(200);
    exit();
}

require_once __DIR__ . "/../informe/informe_auth.php";

$response = [
    "success" => false,
    "message" => "",
    "data" => [],
    "count" => 0,
    "total" => 0,
];

function parse_id_list_v($value)
{
    $ids = [];
    foreach (explode(",", (string) $value) as $part) {
        $id = intval(trim($part));
        if ($id > 0) {
            $ids[] = $id;
        }
    }
    return array_values(array_unique($ids));
}

function to_date_v($v)
{
    $s = trim((string) ($v ?? ""));
    if ($s === "") {
        return null;
    }
    if (preg_match("/^\d{4}-\d{2}-\d{2}/", $s)) {
        return substr($s, 0, 10);
    }
    return null;
}

function str_or_null($v)
{
    $s = trim((string) ($v ?? ""));
    return $s === "" ? null : $s;
}

function firma_ruta_v($origen, $lugar_carga, $destino)
{
    $norm = function ($v) {
        return mb_strtolower(trim((string) ($v ?? "")), "UTF-8");
    };
    $firma = $norm($origen) . "|" . $norm($lugar_carga) . "|" . $norm($destino);
    return $firma === "||" ? null : $firma;
}

function db_column_exists_v($conn, $table, $column)
{
    $stmt = $conn->prepare(
        "SELECT 1
           FROM INFORMATION_SCHEMA.COLUMNS
          WHERE TABLE_SCHEMA = DATABASE()
            AND TABLE_NAME = ?
            AND COLUMN_NAME = ?
          LIMIT 1",
    );
    if (!$stmt) {
        return false;
    }
    $stmt->bind_param("ss", $table, $column);
    if (!$stmt->execute()) {
        $stmt->close();
        return false;
    }
    $row = $stmt->get_result()->fetch_assoc();
    $stmt->close();
    return (bool) $row;
}

function to_datetime_v($v)
{
    $s = trim((string) ($v ?? ""));
    if (preg_match("/^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2})(:\d{2})?/", $s, $m)) {
        return $m[1] . " " . $m[2] . (isset($m[3]) && $m[3] !== "" ? $m[3] : ":00");
    }
    return null;
}

function bind_params_v($stmt, $types, $params)
{
    if ($types === "") {
        return;
    }
    $refs = [$types];
    foreach ($params as $k => $v) {
        $refs[] = &$params[$k];
    }
    call_user_func_array([$stmt, "bind_param"], $refs);
}

function fetch_all_v($conn, $sql, $types, $params, $contexto)
{
    $stmt = $conn->prepare($sql);
    if (!$stmt) {
        throw new Exception("Error preparando $contexto: " . $conn->error);
    }
    bind_params_v($stmt, $types, $params);
    if (!$stmt->execute()) {
        throw new Exception("Error ejecutando $contexto: " . $stmt->error);
    }
    $rows = $stmt->get_result()->fetch_all(MYSQLI_ASSOC);
    $stmt->close();
    return $rows;
}

// Equivale a EXISTS (subconsulta), escrito como subconsulta escalar a
// propósito: MariaDB convierte los EXISTS del WHERE en semi-joins que recorren
// TODO el índice de viaje_tramos (crece con el histórico). Así el plan arranca
// en viajes por el índice de fecha y solo consulta los tramos de cada viaje.
function existe_fila_v($subconsulta)
{
    return "(($subconsulta LIMIT 1) IS NOT NULL)";
}

const RUTA_FRECUENTE_MIN_USOS = 5;
const ORDENES_VIAJES = [
    "reciente",
    "salida_asc",
    "salida_desc",
    "estado",
    "incidencias",
];

try {
    if ($_SERVER["REQUEST_METHOD"] !== "GET") {
        throw new Exception("Método no permitido. Use GET.");
    }

    require_once __DIR__ . "/../db/db.php";

    $user = informes_get_auth_user($conn);
    $es_admin = $user["role"] === "admin";

    $cliente_ids = parse_id_list_v($_GET["cliente_ids"] ?? "");
    if (!$es_admin) {
        $permitidos = informes_get_user_cliente_ids($conn, $user["id"], $user["role"]);
        $cliente_ids = count($cliente_ids) > 0
            ? array_values(array_intersect($cliente_ids, $permitidos))
            : $permitidos;
    }
    $vista_kpis = ($_GET["vista"] ?? "") === "kpis";
    $fecha_desde = to_date_v($_GET["fecha_desde"] ?? "");
    $fecha_hasta = to_date_v($_GET["fecha_hasta"] ?? "");
    $unidad_id = isset($_GET["unidad_id"]) ? intval($_GET["unidad_id"]) : null;
    $estado_f = trim((string) ($_GET["estado"] ?? ""));
    $con_tramos = ($_GET["con_tramos"] ?? "1") !== "0";
    $limit = min(max(intval($_GET["limit"] ?? 200), 1), 500);
    $offset = max(intval($_GET["offset"] ?? 0), 0);

    // Filtros del listado paginado (todos opcionales).
    $busqueda = mb_substr(trim((string) ($_GET["q"] ?? "")), 0, 100, "UTF-8");
    $solo_activos = ($_GET["solo_activos"] ?? "") === "1";
    $con_incidencias = ($_GET["con_incidencias"] ?? "") === "1";
    $con_retraso = ($_GET["con_retraso"] ?? "") === "1";
    $orden = in_array($_GET["orden"] ?? "", ORDENES_VIAJES, true)
        ? $_GET["orden"]
        : "reciente";
    $incluir_resumen = ($_GET["incluir_resumen"] ?? "") === "1";
    // Listado del admin: sin completados ni cancelados (no se listan ni se
    // cuentan en el total/paginación). El resumen de KPIs sí los incluye.
    $sin_historial = ($_GET["sin_historial"] ?? "") === "1";
    // Vista del admin agrupada por cliente: en vez de una página de viajes
    // devuelve TODOS los clientes con viajes en el filtro (en el orden del
    // listado) y sus conteos. Los viajes de un cliente se piden aparte, al
    // expandirlo. Paginar por viaje dejaba fuera a los clientes cuyos viajes
    // no cabían en la página.
    $por_cliente = ($_GET["por_cliente"] ?? "") === "1";

    // Referencia de "ahora" para calcular retrasos. El navegador manda su hora
    // local para que el servidor calcule igual que el frontend.
    $ahora = to_datetime_v($_GET["ahora"] ?? "");
    if ($ahora) {
        $stmt_ahora = $conn->prepare("SET @bitacora_ahora = CAST(? AS DATETIME)");
        $stmt_ahora->bind_param("s", $ahora);
        $stmt_ahora->execute();
        $stmt_ahora->close();
    } else {
        $conn->query("SET @bitacora_ahora = NOW()");
    }

    $has_regreso_origen = db_column_exists_v(
        $conn,
        "viaje_tramos",
        "requiere_regreso_origen",
    );

    $estados_validos = ["planificado", "en_curso", "completado", "cancelado"];

    // Un viaje cancelado trae también sus tramos cancelados, con cualquier
    // filtro, para que un admin pueda elegir cuáles reactivar al reabrir el viaje.
    // Los viajes activos siguen sin mostrar sus tramos cancelados.
    $incluir_tramos_cancelados = $vista_kpis || $estado_f === "cancelado";
    $filtro_tramo_cancelado = function ($alias_tramo, $alias_viaje) use ($incluir_tramos_cancelados) {
        return $incluir_tramos_cancelados
            ? ""
            : "AND ($alias_tramo.estado <> 'cancelado' OR $alias_viaje.estado = 'cancelado')";
    };
    $estado_tramo_visible = $filtro_tramo_cancelado("vt", "v");

    // Tramos que el listado muestra del viaje v (mismo criterio que $estado_tramo_visible).
    $tramo_visible = function ($a) use ($filtro_tramo_cancelado) {
        return "$a.viaje_id = v.id AND $a.eliminado_at IS NULL " .
            $filtro_tramo_cancelado($a, "v");
    };

    // Misma regla que _calcRetrasoTramo() del frontend.
    $retraso_tramo = function ($a) use ($has_regreso_origen) {
        $regreso = $has_regreso_origen
            ? " OR ($a.requiere_regreso_origen = 1
                    AND $a.regreso_origen_programado IS NOT NULL
                    AND COALESCE($a.regreso_origen_real, @bitacora_ahora) > $a.regreso_origen_programado)"
            : "";
        return "$a.estado <> 'cancelado' AND (
                ($a.estado IN ('pendiente', 'en_curso')
                    AND $a.salida_patio IS NOT NULL
                    AND COALESCE($a.salida_patio_real, @bitacora_ahora) > $a.salida_patio)
             OR ($a.estado = 'en_curso'
                    AND $a.cita_carga IS NOT NULL
                    AND COALESCE($a.cita_carga_real, @bitacora_ahora) > $a.cita_carga)
             OR ($a.descarga_programada IS NOT NULL
                    AND COALESCE($a.descarga_real, @bitacora_ahora) > $a.descarga_programada)
             $regreso)";
    };

    $sql_viaje_con_retraso = "(v.estado <> 'cancelado' AND " . existe_fila_v(
        "SELECT 1 FROM viaje_tramos tr
          WHERE " . $tramo_visible("tr") . " AND " . $retraso_tramo("tr"),
    ) . ")";
    $sql_viaje_con_incidencias = existe_fila_v(
        "SELECT 1
           FROM viaje_incidencias vi
          INNER JOIN viaje_tramos ti ON ti.id = vi.tramo_id
          WHERE vi.viaje_id = v.id AND " . $tramo_visible("ti"),
    );

    // Condiciones del WHERE. Cada una lleva sus parámetros y una clave para
    // poder excluirla (las facetas de unidad ignoran el filtro de unidad).
    $conds = [];
    $agregar_cond = function ($sql, $types = "", $params = [], $clave = "") use (&$conds) {
        $conds[] = [$sql, $types, $params, $clave];
    };

    $agregar_cond("c.activo = 1");
    $agregar_cond("u.activo = 1");
    $agregar_cond("v.eliminado_at IS NULL");

    if (count($cliente_ids) > 0) {
        $ph = implode(",", array_fill(0, count($cliente_ids), "?"));
        $agregar_cond(
            "v.cliente_id IN ($ph)",
            str_repeat("i", count($cliente_ids)),
            $cliente_ids,
        );
    } elseif ($vista_kpis || isset($_GET["cliente_ids"]) || !$es_admin) {
        $agregar_cond("1 = 0");
    }

    if ($unidad_id > 0) {
        $agregar_cond("v.unidad_id = ?", "i", [$unidad_id], "unidad");
    }

    if ($fecha_desde) {
        $agregar_cond(
            "(v.fecha_fin >= ? OR (v.fecha_fin IS NULL AND v.fecha_inicio >= ?))",
            "ss",
            [$fecha_desde, $fecha_desde],
        );
    }
    if ($fecha_hasta) {
        $agregar_cond("v.fecha_inicio <= ?", "s", [$fecha_hasta]);
    }

    if (in_array($estado_f, $estados_validos, true)) {
        $agregar_cond("v.estado = ?", "s", [$estado_f]);
    }

    // El listado de viajes conserva su visibilidad. Los KPIs incluyen cancelaciones operativas.
    // El listado normal solo muestra viajes con al menos un tramo activo.
    $estado_tramo_activo = $vista_kpis ? "" : "AND vt_activos.estado <> 'cancelado'";
    if ($estado_f !== "cancelado") {
        $tiene_tramo_visible = existe_fila_v(
            "SELECT 1
               FROM viaje_tramos vt_activos
              WHERE vt_activos.viaje_id = v.id
                $estado_tramo_activo
                AND vt_activos.eliminado_at IS NULL",
        );
        $agregar_cond(
            $vista_kpis
                ? "(v.estado = 'cancelado' OR $tiene_tramo_visible)"
                : $tiene_tramo_visible,
        );
    }

    if ($solo_activos) {
        $agregar_cond("v.estado NOT IN ('completado', 'cancelado')");
    }
    if ($sin_historial) {
        $agregar_cond("v.estado NOT IN ('completado', 'cancelado')", "", [], "historial");
    }
    if ($con_retraso) {
        $agregar_cond($sql_viaje_con_retraso);
    }
    if ($con_incidencias) {
        $agregar_cond($sql_viaje_con_incidencias);
    }

    if ($busqueda !== "") {
        // utf8mb4_unicode_ci: la búsqueda ignora mayúsculas y acentos.
        $like = "%" . addcslashes($busqueda, "%_\\") . "%";
        $agregar_cond(
            "(v.folio LIKE ?
              OR u.economico LIKE ?
              OR u.placas LIKE ?
              OR u.operador LIKE ?
              OR c.nombre LIKE ?
              OR " . existe_fila_v(
                "SELECT 1 FROM viaje_tramos tq
                  WHERE " . $tramo_visible("tq") . "
                    AND (tq.ruta LIKE ? OR tq.origen LIKE ? OR tq.lugar_carga LIKE ?
                         OR tq.destino LIKE ? OR tq.instrucciones LIKE ?)",
            ) . ")",
            str_repeat("s", 10),
            array_fill(0, 10, $like),
        );
    }

    $armar_where = function ($excluir = "") use (&$conds) {
        $sql = [];
        $types = "";
        $params = [];
        foreach ($conds as [$c_sql, $c_types, $c_params, $c_clave]) {
            if ($excluir !== "" && $c_clave === $excluir) {
                continue;
            }
            $sql[] = $c_sql;
            $types .= $c_types;
            foreach ($c_params as $p) {
                $params[] = $p;
            }
        }
        return [implode(" AND ", $sql), $types, $params];
    };

    [$where_sql, $types, $params] = $armar_where();

    $from_sql = "
        FROM viajes v
        INNER JOIN clientes c ON c.id = v.cliente_id
        INNER JOIN unidades u ON u.id = v.unidad_id
    ";

    // ── Fase 1: ids de la página ────────────────────────────────────────────
    // Se ordena y pagina solo sobre viajes (índices), sin agregar tramos de
    // todo el universo. El detalle se arma después únicamente para la página.
    $sql_salida = "COALESCE((
            SELECT MIN(ts.salida_patio) FROM viaje_tramos ts
             WHERE " . $tramo_visible("ts") . "
        ), v.created_at)";
    $sql_num_incidencias = "(
            SELECT COUNT(*)
              FROM viaje_incidencias vi2
             INNER JOIN viaje_tramos ti2 ON ti2.id = vi2.tramo_id
             WHERE vi2.viaje_id = v.id AND " . $tramo_visible("ti2") . "
        )";
    // "Próxima salida" parte de hoy: primero los viajes activos que salen hoy
    // o después (el más próximo arriba); luego los activos de días anteriores
    // y al final el historial (completados y cancelados), ambos del más
    // reciente al más antiguo. Antes era ascendente desde el inicio del rango
    // (hoy − 30 días): la página 1 se llenaba de viajes de hace un mes y los
    // recién registrados por los clientes quedaban en las últimas páginas.
    $sql_grupo_salida = "(CASE
            WHEN v.estado IN ('completado', 'cancelado') THEN 2
            WHEN orden_salida >= DATE(@bitacora_ahora) THEN 0
            ELSE 1
        END)";
    $ordenes_sql = [
        "reciente" => "v.fecha_inicio DESC, v.created_at DESC, v.id DESC",
        "salida_asc" =>
            "$sql_grupo_salida ASC,
             CASE WHEN $sql_grupo_salida = 0 THEN orden_salida END ASC,
             orden_salida DESC, orden_retraso DESC, orden_incidencias DESC, v.created_at ASC, v.id ASC",
        "salida_desc" =>
            "orden_salida DESC, orden_retraso DESC, orden_incidencias DESC, v.id DESC",
        "estado" =>
            "FIELD(v.estado, 'en_curso', 'planificado', 'completado', 'cancelado') ASC, orden_salida DESC, v.id DESC",
        "incidencias" =>
            "orden_incidencias DESC, orden_retraso DESC, orden_salida DESC, v.id DESC",
    ];
    $select_orden = $orden === "reciente"
        ? ""
        : ",
            $sql_salida AS orden_salida,
            $sql_viaje_con_retraso AS orden_retraso,
            $sql_num_incidencias AS orden_incidencias";

    if ($por_cliente) {
        // Clientes en el orden en que aparece su primer viaje del listado,
        // con los conteos del encabezado de cada grupo. Mismo criterio que el
        // frontend (_resumenViaje / _esViajeNuevo): estado operativo según
        // sus tramos visibles, retraso y "ingresado hoy".
        $select_cliente = $orden === "reciente"
            ? ", $sql_viaje_con_retraso AS orden_retraso"
            : $select_orden;
        $filas_clientes = fetch_all_v(
            $conn,
            "SELECT v.cliente_id, c.nombre AS cliente, v.estado,
                    (SELECT CONCAT(COUNT(*), ',',
                                   COALESCE(SUM(tc.estado = 'completado'), 0), ',',
                                   COALESCE(SUM(tc.estado = 'en_curso'), 0))
                       FROM viaje_tramos tc
                      WHERE " . $tramo_visible("tc") . ") AS tramos_resumen,
                    DATE(CASE
                      WHEN v.created_at > DATE_ADD(NOW(), INTERVAL 2 MINUTE)
                      THEN DATE_SUB(v.created_at, INTERVAL 6 HOUR)
                      ELSE v.created_at
                    END) = DATE(@bitacora_ahora) AS nuevo_hoy
                    $select_cliente
               $from_sql
              WHERE $where_sql
              ORDER BY {$ordenes_sql[$orden]}",
            $types,
            $params,
            "clientes del listado",
        );
        $clientes = [];
        foreach ($filas_clientes as $f) {
            $id = (int) $f["cliente_id"];
            if (!isset($clientes[$id])) {
                $clientes[$id] = [
                    "cliente_id" => $id,
                    "cliente" => (string) $f["cliente"],
                    "viajes" => 0,
                    "en_curso" => 0,
                    "planificados" => 0,
                    "con_retraso" => 0,
                    "nuevos_hoy" => 0,
                ];
            }
            [$t_total, $t_completados, $t_en_curso] = array_map(
                "intval",
                explode(",", (string) ($f["tramos_resumen"] ?? "0,0,0")) + [0, 0, 0],
            );
            $estado_operativo = $f["estado"] === "cancelado"
                ? "cancelado"
                : ($t_total > 0 && $t_completados >= $t_total
                    ? "completado"
                    : ($t_en_curso > 0 || $t_completados > 0 ? "en_curso" : $f["estado"]));
            $clientes[$id]["viajes"]++;
            if ($estado_operativo === "en_curso") {
                $clientes[$id]["en_curso"]++;
            } elseif ($estado_operativo === "planificado") {
                $clientes[$id]["planificados"]++;
            }
            if ((int) ($f["orden_retraso"] ?? 0)) {
                $clientes[$id]["con_retraso"]++;
            }
            if ((int) ($f["nuevo_hoy"] ?? 0)) {
                $clientes[$id]["nuevos_hoy"]++;
            }
        }
        $response["clientes"] = array_values($clientes);
        $filas_ids = [];
    } else {
        $filas_ids = fetch_all_v(
            $conn,
            "SELECT v.id $select_orden
               $from_sql
              WHERE $where_sql
              ORDER BY {$ordenes_sql[$orden]}
              LIMIT ? OFFSET ?",
            $types . "ii",
            array_merge($params, [$limit, $offset]),
            "página de viajes",
        );
    }
    $page_ids = array_map(function ($r) {
        return (int) $r["id"];
    }, $filas_ids);

    // ── Fase 2: detalle solo de la página ───────────────────────────────────
    $viajes = [];
    $viaje_ids = [];

    if (count($page_ids) > 0) {
        $ph_page = implode(",", array_fill(0, count($page_ids), "?"));
        $sql_viajes = "
            SELECT
                v.id                       AS viaje_id,
                v.cliente_id,
                c.nombre                   AS cliente,
                v.unidad_id,
                u.economico                AS unidad,
                u.placas,
                u.operador,
                u.telefonos                AS telefono,
                u.equipos                  AS id_equipos,
                v.folio,
                v.fecha_inicio,
                v.fecha_fin,
                v.estado,
                v.notas,
                v.created_by_usuario_id,
                CASE
                  WHEN v.created_at > DATE_ADD(NOW(), INTERVAL 2 MINUTE)
                  THEN DATE_SUB(v.created_at, INTERVAL 6 HOUR)
                  ELSE v.created_at
                END AS created_at,
                CASE
                  WHEN v.updated_at > DATE_ADD(NOW(), INTERVAL 2 MINUTE)
                  THEN DATE_SUB(v.updated_at, INTERVAL 6 HOUR)
                  ELSE v.updated_at
                END AS updated_at,
                COUNT(vt.id)               AS total_tramos,
                SUM(vt.estado = 'completado') AS tramos_completados,
                MIN(vt.salida_patio)       AS primera_salida,
                MAX(vt.descarga_programada) AS ultima_descarga
            FROM viajes v
            INNER JOIN clientes c ON c.id = v.cliente_id
            INNER JOIN unidades u ON u.id = v.unidad_id
            LEFT JOIN viaje_tramos vt
              ON vt.viaje_id = v.id
             $estado_tramo_visible
             AND vt.eliminado_at IS NULL
            WHERE v.id IN ($ph_page)
            GROUP BY v.id
        ";
        $filas_detalle = fetch_all_v(
            $conn,
            $sql_viajes,
            str_repeat("i", count($page_ids)),
            $page_ids,
            "detalle de viajes",
        );
        $detalle_por_id = [];
        foreach ($filas_detalle as $row) {
            $detalle_por_id[(int) $row["viaje_id"]] = $row;
        }

        // Respeta el orden de la fase 1.
        foreach ($page_ids as $vid) {
            if (!isset($detalle_por_id[$vid])) {
                continue;
            }
            $row = $detalle_por_id[$vid];
            $viaje_ids[] = $vid;

            $es_multi_dia =
                $row["fecha_fin"] !== null &&
                $row["fecha_fin"] !== $row["fecha_inicio"];

            $viajes[$vid] = [
                "viaje_id" => $vid,
                "cliente_id" => (int) $row["cliente_id"],
                "cliente" => (string) $row["cliente"],
                "unidad_id" => (int) $row["unidad_id"],
                "unidad" => (string) $row["unidad"],
                "placas" => (string) $row["placas"],
                "operador" => (string) $row["operador"],
                "telefono" => (string) $row["telefono"],
                "id_equipos" => (string) $row["id_equipos"],
                "folio" => (string) $row["folio"],
                "fecha_inicio" => (string) $row["fecha_inicio"],
                "fecha_fin" => $row["fecha_fin"]
                    ? (string) $row["fecha_fin"]
                    : null,
                "es_multi_dia" => $es_multi_dia,
                "estado" => (string) $row["estado"],
                "notas" => $row["notas"] ? (string) $row["notas"] : null,
                "total_tramos" => (int) $row["total_tramos"],
                "tramos_completados" => (int) $row["tramos_completados"],
                "primera_salida" => $row["primera_salida"]
                    ? (string) $row["primera_salida"]
                    : null,
                "ultima_descarga" => $row["ultima_descarga"]
                    ? (string) $row["ultima_descarga"]
                    : null,
                "created_at" => (string) $row["created_at"],
                "updated_at" => (string) $row["updated_at"],
                "tramos" => [],
            ];
        }
    }

    if ($con_tramos && count($viaje_ids) > 0) {
        $ph_v = implode(",", array_fill(0, count($viaje_ids), "?"));
        $select_regreso_origen = $has_regreso_origen
            ? "vt.requiere_regreso_origen,
                vt.regreso_origen_programado,
                vt.regreso_origen_real,"
            : "0 AS requiere_regreso_origen,
                NULL AS regreso_origen_programado,
                NULL AS regreso_origen_real,";
        $sql_t = "
            SELECT
                vt.id, vt.viaje_id, vt.tramo_numero,
                d_match.id AS despacho_id,
                vt.origen, vt.lugar_carga, vt.destino, vt.ruta,
                vt.instrucciones,
                vt.operador_monitoreo,
                vt.gps_estado, vt.gps_timestamp,
                vt.salida_patio,      vt.salida_patio_real,
                vt.cita_carga,        vt.cita_carga_real,
                vt.salida_carga,      vt.salida_carga_real,
                vt.descarga_programada, vt.descarga_real, vt.vacio_real,
                $select_regreso_origen
                vt.estado, vt.created_at, vt.updated_at
            FROM viaje_tramos vt
            INNER JOIN viajes v_match
              ON v_match.id = vt.viaje_id
            LEFT JOIN despachos d_match
              ON d_match.cliente_id = v_match.cliente_id
             AND d_match.unidad_id = v_match.unidad_id
             AND d_match.folio = v_match.folio
             AND d_match.tramo_numero = vt.tramo_numero
             AND d_match.fecha_programada = DATE(
               COALESCE(vt.salida_patio, v_match.fecha_inicio)
             )
            WHERE vt.viaje_id IN ($ph_v)
              {$filtro_tramo_cancelado("vt", "v_match")}
              AND vt.eliminado_at IS NULL
            ORDER BY vt.viaje_id ASC, vt.tramo_numero ASC
        ";

        $stmt_t = $conn->prepare($sql_t);
        if (!$stmt_t) {
            throw new Exception(
                "Error preparando consulta de tramos: " . $conn->error,
            );
        }

        $refs_t = [str_repeat("i", count($viaje_ids))];
        $copy_ids = $viaje_ids;
        foreach ($copy_ids as $k => $v) {
            $refs_t[] = &$copy_ids[$k];
        }
        call_user_func_array([$stmt_t, "bind_param"], $refs_t);

        if (!$stmt_t->execute()) {
            throw new Exception(
                "Error ejecutando consulta de tramos: " . $stmt_t->error,
            );
        }

        $res_t = $stmt_t->get_result();
        while ($t = $res_t->fetch_assoc()) {
            $vid = (int) $t["viaje_id"];
            if (!isset($viajes[$vid])) {
                continue;
            }
            $viajes[$vid]["tramos"][] = [
                "id" => (int) $t["id"],
                "viaje_id" => $vid,
                "tramo_numero" => (int) $t["tramo_numero"],
                "despacho_id" => $t["despacho_id"] !== null
                    ? (int) $t["despacho_id"]
                    : null,
                "origen" => (string) $t["origen"],
                "lugar_carga" => (string) $t["lugar_carga"],
                "destino" => (string) $t["destino"],
                "ruta" => (string) $t["ruta"],
                "instrucciones" => (string) $t["instrucciones"],
                "operador_monitoreo" => $t["operador_monitoreo"]
                    ? (string) $t["operador_monitoreo"]
                    : null,
                "gps_estado" => $t["gps_estado"]
                    ? (string) $t["gps_estado"]
                    : null,
                "gps_timestamp" => $t["gps_timestamp"]
                    ? (string) $t["gps_timestamp"]
                    : null,
                "salida_patio" => $t["salida_patio"]
                    ? (string) $t["salida_patio"]
                    : null,
                "salida_patio_real" => $t["salida_patio_real"]
                    ? (string) $t["salida_patio_real"]
                    : null,
                "cita_carga" => $t["cita_carga"]
                    ? (string) $t["cita_carga"]
                    : null,
                "cita_carga_real" => $t["cita_carga_real"]
                    ? (string) $t["cita_carga_real"]
                    : null,
                "salida_carga" => $t["salida_carga"]
                    ? (string) $t["salida_carga"]
                    : null,
                "salida_carga_real" => $t["salida_carga_real"]
                    ? (string) $t["salida_carga_real"]
                    : null,
                "descarga_programada" => $t["descarga_programada"]
                    ? (string) $t["descarga_programada"]
                    : null,
                "descarga_real" => $t["descarga_real"]
                    ? (string) $t["descarga_real"]
                    : null,
                "vacio_real" => $t["vacio_real"]
                    ? (string) $t["vacio_real"]
                    : null,
                "requiere_regreso_origen" =>
                    (int) ($t["requiere_regreso_origen"] ?? 0),
                "regreso_origen_programado" => $t["regreso_origen_programado"]
                    ? (string) $t["regreso_origen_programado"]
                    : null,
                "regreso_origen_real" => $t["regreso_origen_real"]
                    ? (string) $t["regreso_origen_real"]
                    : null,
                "estado" => (string) $t["estado"],
                // Enriquecimiento desde el catálogo de rutas (se llena más abajo)
                "veces_usada" => 0,
                "es_ruta_frecuente" => false,
                "es_favorito" => false,
                "incidencias" => [],
            ];
        }
        $stmt_t->close();

        $cliente_ids_pagina = [];
        foreach ($viajes as $vw) {
            $cliente_ids_pagina[(int) $vw["cliente_id"]] = true;
        }
        $cliente_ids_pagina = array_keys($cliente_ids_pagina);

        if (count($cliente_ids_pagina) > 0) {
            $ph_c = implode(
                ",",
                array_fill(0, count($cliente_ids_pagina), "?"),
            );
            $sql_cat = "
                SELECT cliente_id, firma_ruta, veces_usada, es_favorito
                  FROM tramos_catalogo
                 WHERE activo = 1
                   AND firma_ruta IS NOT NULL
                   AND cliente_id IN ($ph_c)
            ";
            $stmt_cat = $conn->prepare($sql_cat);
            if ($stmt_cat) {
                $refs_cat = [str_repeat("i", count($cliente_ids_pagina))];
                $copy_cat = $cliente_ids_pagina;
                foreach ($copy_cat as $k => $v) {
                    $refs_cat[] = &$copy_cat[$k];
                }
                call_user_func_array([$stmt_cat, "bind_param"], $refs_cat);
                $stmt_cat->execute();
                $res_cat = $stmt_cat->get_result();

                $catalogo = [];
                while ($cr = $res_cat->fetch_assoc()) {
                    $key = (int) $cr["cliente_id"] . "|" . $cr["firma_ruta"];
                    $catalogo[$key] = [
                        "veces_usada" => (int) $cr["veces_usada"],
                        "es_favorito" => (int) $cr["es_favorito"] === 1,
                    ];
                }
                $stmt_cat->close();

                foreach ($viajes as $vid => &$vref) {
                    $cid = (int) $vref["cliente_id"];
                    foreach ($vref["tramos"] as &$tref) {
                        $firma = firma_ruta_v(
                            $tref["origen"],
                            $tref["lugar_carga"],
                            $tref["destino"],
                        );
                        if ($firma === null) {
                            continue;
                        }
                        $key = $cid . "|" . $firma;
                        if (isset($catalogo[$key])) {
                            $tref["veces_usada"] =
                                $catalogo[$key]["veces_usada"];
                            $tref["es_favorito"] =
                                $catalogo[$key]["es_favorito"];
                            $tref["es_ruta_frecuente"] =
                                $catalogo[$key]["veces_usada"] >=
                                RUTA_FRECUENTE_MIN_USOS;
                        }
                    }
                    unset($tref);
                }
                unset($vref);
            }
        }

        if (count($viaje_ids) > 0) {
            $ph_inc = implode(",", array_fill(0, count($viaje_ids), "?"));
            $sql_inc = "
                SELECT id, viaje_id, tramo_id, tipo, severidad, fecha, direccion, notas, created_at
                  FROM viaje_incidencias
                 WHERE viaje_id IN ($ph_inc)
                 ORDER BY tramo_id ASC, fecha ASC
            ";
            $stmt_inc = $conn->prepare($sql_inc);
            if ($stmt_inc) {
                $refs_inc = [str_repeat("i", count($viaje_ids))];
                $copy_inc = $viaje_ids;
                foreach ($copy_inc as $k => $v) {
                    $refs_inc[] = &$copy_inc[$k];
                }
                call_user_func_array([$stmt_inc, "bind_param"], $refs_inc);
                $stmt_inc->execute();
                $res_inc = $stmt_inc->get_result();
                while ($inc = $res_inc->fetch_assoc()) {
                    $vid = (int) $inc["viaje_id"];
                    $tid = (int) $inc["tramo_id"];
                    if (!isset($viajes[$vid])) {
                        continue;
                    }
                    foreach ($viajes[$vid]["tramos"] as &$tramo) {
                        if ($tramo["id"] === $tid) {
                            $tramo["incidencias"][] = [
                                "id" => (int) $inc["id"],
                                "tramo_id" => $tid,
                                "tramo_numero" => (int) $tramo["tramo_numero"],
                                "tramo_origen" => (string) $tramo["origen"],
                                "tramo_destino" => (string) $tramo["destino"],
                                "ruta_tramo" => (string) $tramo["ruta"],
                                "tipo" => (string) $inc["tipo"],
                                "severidad" => (string) $inc["severidad"],
                                "fecha" => (string) $inc["fecha"],
                                "direccion" => $inc["direccion"]
                                    ? (string) $inc["direccion"]
                                    : null,
                                "notas" => $inc["notas"]
                                    ? (string) $inc["notas"]
                                    : null,
                                "created_at" => (string) $inc["created_at"],
                            ];
                            break;
                        }
                    }
                    unset($tramo);
                }
                $stmt_inc->close();
            }
        }
    }

    if ($incluir_resumen) {
        // El resumen (KPIs) cubre también el historial aunque el listado lo
        // excluya; el total del listado sale de "activos" (ver abajo).
        [$where_resumen, $types_resumen, $params_resumen] = $armar_where("historial");
        $sql_count = "
            SELECT
                COUNT(*) AS total,
                COALESCE(SUM(v.estado = 'planificado'), 0) AS planificados,
                COALESCE(SUM(v.estado = 'en_curso'), 0)    AS en_curso,
                COALESCE(SUM(v.estado = 'completado'), 0)  AS completados,
                COALESCE(SUM(v.estado = 'cancelado'), 0)   AS cancelados,
                COALESCE(SUM(v.estado NOT IN ('completado', 'cancelado')), 0) AS activos,
                COALESCE(SUM(v.estado = 'en_curso' AND $sql_viaje_con_retraso), 0)
                    AS en_curso_con_retraso,
                COALESCE(SUM(v.estado = 'completado' AND $sql_viaje_con_retraso), 0)
                    AS completados_con_retraso,
                COALESCE(SUM(v.estado NOT IN ('completado', 'cancelado') AND $sql_viaje_con_incidencias), 0)
                    AS activos_con_incidencias
            $from_sql
            WHERE $where_resumen
        ";
        $fila_count = fetch_all_v(
            $conn,
            $sql_count,
            $types_resumen,
            $params_resumen,
            "conteo",
        )[0] ?? [];
        // Sin historial, los viajes del listado son exactamente los "activos"
        // del resumen (mismos filtros salvo el de historial).
        $total = (int) ($fila_count[$sin_historial ? "activos" : "total"] ?? 0);
    } else {
        $sql_count = "SELECT COUNT(*) AS total $from_sql WHERE $where_sql";
        $fila_count = fetch_all_v($conn, $sql_count, $types, $params, "conteo")[0] ?? [];
        $total = (int) ($fila_count["total"] ?? 0);
    }

    if ($incluir_resumen) {
        $resumen = [];
        foreach ($fila_count as $k => $val) {
            $resumen[$k] = (int) $val;
        }
        $response["resumen"] = $resumen;

        // Opciones del filtro de unidad: todo el universo filtrado, sin el
        // propio filtro de unidad.
        [$where_f, $types_f, $params_f] = $armar_where("unidad");
        $filas_unidades = fetch_all_v(
            $conn,
            "SELECT u.id AS unidad_id, u.economico AS unidad, c.nombre AS cliente,
                    COUNT(*) AS viajes
               $from_sql
              WHERE $where_f
              GROUP BY u.id, u.economico, c.nombre
              ORDER BY u.economico, c.nombre
              LIMIT 2000",
            $types_f,
            $params_f,
            "unidades del filtro",
        );
        $response["facetas"] = [
            "unidades" => array_map(function ($r) {
                return [
                    "unidad_id" => (int) $r["unidad_id"],
                    "unidad" => (string) $r["unidad"],
                    "cliente" => (string) $r["cliente"],
                    "viajes" => (int) $r["viajes"],
                ];
            }, $filas_unidades),
        ];
    }

    $response["success"] = true;
    $response["message"] = "Viajes obtenidos correctamente";
    $response["data"] = array_values($viajes);
    $response["count"] = count($viajes);
    $response["total"] = $total;
    $response["limit"] = $limit;
    $response["offset"] = $offset;
    $response["orden"] = $orden;
} catch (Exception $e) {
    http_response_code(informes_exception_code($e));
    $response["success"] = false;
    $response["message"] = "Error: " . $e->getMessage();
} finally {
    if (isset($conn) && $conn) {
        $conn->close();
    }
}

echo json_encode($response, JSON_UNESCAPED_UNICODE);
exit();
