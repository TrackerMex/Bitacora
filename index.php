<?php
// Sirve la app directamente (sin redirigir a src/index.html) para que la
// barra de direcciones muestre solo el dominio. Las llamadas a la API siguen
// en /src/..., que el frontend calcula a partir de la URL.
header("Content-Type: text/html; charset=utf-8");
header("Cache-Control: no-cache, no-store, must-revalidate");
readfile(__DIR__ . "/src/index.html");
exit;
