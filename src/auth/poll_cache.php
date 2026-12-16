<?php
// Short per-session cache for the admin polling endpoints.
//
// The Hostinger DB user allows 500 connections/hour, shared by every request.
// Browser tabs loaded before the 5-minute polling change still poll every
// 60-90 s. With this cache a repeat poll from the same session within
// POLL_CACHE_TTL is answered without opening a DB connection.
//
// The cache is keyed by the token hash, so a response is only served back to
// the session that produced it. The token's signature and expiry are checked
// first (no DB needed).
// ponytail: files in the container's temp dir, lost on redeploy; fine for a
// few minutes of cache. Move to APCu/Redis if more endpoints need it.

require_once __DIR__ . '/jwt.php';

// Below the 5-minute client interval, so up-to-date tabs always hit the DB.
const POLL_CACHE_TTL = 240;

function poll_cache_path($name) {
  $token = get_bearer_token();
  if ($token === '') {
    return '';
  }
  try {
    jwt_decode_payload($token);
  } catch (Exception $e) {
    return '';
  }
  return sys_get_temp_dir() . '/bitacora_poll_' . $name . '_' . hash('sha256', $token);
}

// Prints the cached body and exits if it is fresh; otherwise returns.
function poll_cache_serve($name) {
  $path = poll_cache_path($name);
  if ($path === '' || !is_file($path) || time() - filemtime($path) >= POLL_CACHE_TTL) {
    return;
  }
  $body = @file_get_contents($path);
  if ($body === false || $body === '') {
    return;
  }
  echo $body;
  exit();
}

function poll_cache_store($name, $body) {
  $path = poll_cache_path($name);
  if ($path !== '') {
    @file_put_contents($path, $body, LOCK_EX);
  }
}

function poll_cache_clear($name) {
  $path = poll_cache_path($name);
  if ($path !== '') {
    @unlink($path);
  }
}
