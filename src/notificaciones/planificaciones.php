<?php

// Notificaciones de planificaciones registradas por clientes (solo admins).
//
// GET                          -> detecta viajes nuevos y lista las notificaciones
// POST {accion: "marcar_leida", id}      -> marca una como leída
// POST {accion: "marcar_leidas", ids: []} -> marca varias (popup)
// POST {accion: "marcar_todas"}          -> marca todas como leídas

error_reporting(0);
ini_set("display_errors", 0);

header("Content-Type: application/json; charset=utf-8");
header("Access-Control-Allow-Origin: *");
header("Access-Control-Allow-Methods: GET, POST, OPTIONS");
header("Access-Control-Allow-Headers: Content-Type, Authorization");
header("Cache-Control: no-store, no-cache, must-revalidate, max-age=0");

if ($_SERVER["REQUEST_METHOD"] === "OPTIONS") {
    http_response_code(200);
    exit();
}

require_once __DIR__ . "/../informe/informe_auth.php";
require_once __DIR__ . "/notificaciones_lib.php";
require_once __DIR__ . "/../auth/poll_cache.php";

// Tabs that poll more often than every 5 min get the cached answer (no DB).
if ($_SERVER["REQUEST_METHOD"] === "GET") {
    poll_cache_serve("notif");
}

$response = ["success" => false, "message" => ""];

try {
    require_once __DIR__ . "/../db/db.php";

    $user = informes_get_auth_user($conn);
    if ($user["role"] !== "admin") {
        throw new Exception("Solo administradores.", 403);
    }

    $metodo = $_SERVER["REQUEST_METHOD"];
    if ($metodo === "POST") {
        $body = json_decode(file_get_contents("php://input") ?: "{}", true) ?: [];
        $accion = (string) ($body["accion"] ?? "");
        if ($accion === "marcar_leida") {
            $id = intval($body["id"] ?? 0);
            if ($id <= 0) {
                throw new Exception("Falta el id de la notificación.", 400);
            }
            notif_marcar_leidas($conn, $user["id"], [$id]);
        } elseif ($accion === "marcar_leidas") {
            $ids = is_array($body["ids"] ?? null) ? array_slice($body["ids"], 0, 100) : [];
            $ids = array_filter(array_map("intval", $ids), function ($id) {
                return $id > 0;
            });
            if (count($ids) === 0) {
                throw new Exception("Faltan los ids de las notificaciones.", 400);
            }
            notif_marcar_leidas($conn, $user["id"], $ids);
        } elseif ($accion === "marcar_todas") {
            notif_marcar_leidas($conn, $user["id"]);
        } else {
            throw new Exception("Acción no válida.", 400);
        }
    } elseif ($metodo === "GET") {
        // La detección no debe tumbar la consulta: si falla, se listan las ya
        // detectadas y se reintenta en la siguiente consulta.
        try {
            notif_detectar_planificaciones($conn);
        } catch (Exception $e) {
            error_log("[notificaciones] detección falló: " . $e->getMessage());
        }
    } else {
        throw new Exception("Método no permitido.", 405);
    }

    $lista = notif_listar_planificaciones($conn, $user["id"]);
    $response["success"] = true;
    $response["data"] = $lista["items"];
    $response["no_leidas"] = $lista["no_leidas"];
} catch (Exception $e) {
    http_response_code(informes_exception_code($e));
    $response["success"] = false;
    $response["message"] = "Error: " . $e->getMessage();
} finally {
    if (isset($conn) && $conn) {
        $conn->close();
    }
}

$body = json_encode($response, JSON_UNESCAPED_UNICODE);
if ($response["success"]) {
    if ($_SERVER["REQUEST_METHOD"] === "GET") {
        poll_cache_store("notif", $body);
    } else {
        // Marked as read: the next poll must not return the old list.
        poll_cache_clear("notif");
    }
}
echo $body;
exit();
