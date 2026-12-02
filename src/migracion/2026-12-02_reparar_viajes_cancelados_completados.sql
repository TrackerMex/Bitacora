-- Repara viajes que quedaron en estado 'cancelado' aunque todos sus tramos
-- activos están completados (se canceló un viaje ya terminado). Esos viajes
-- se ven grises y no ofrecen "Reabrir viaje", porque esa acción solo aplica
-- a viajes 'completado'.
--
-- Solo toca viajes sin tramos cancelados: si algún tramo se canceló, la
-- cancelación fue parcial/real y se deja como está para revisión manual.

-- 1) Revisar primero qué viajes se van a corregir.
SELECT v.id, v.folio, v.cliente_id, v.unidad_id, v.estado, v.updated_at,
       COUNT(vt.id) AS tramos
  FROM viajes v
  INNER JOIN viaje_tramos vt
    ON vt.viaje_id = v.id AND vt.eliminado_at IS NULL
 WHERE v.estado = 'cancelado'
   AND v.eliminado_at IS NULL
 GROUP BY v.id
HAVING SUM(vt.estado = 'completado') = COUNT(vt.id);

-- 2) Corregirlos.
UPDATE viajes v
   SET v.estado = 'completado'
 WHERE v.estado = 'cancelado'
   AND v.eliminado_at IS NULL
   AND EXISTS (
     SELECT 1 FROM viaje_tramos vt
      WHERE vt.viaje_id = v.id AND vt.eliminado_at IS NULL
   )
   AND NOT EXISTS (
     SELECT 1 FROM viaje_tramos vt
      WHERE vt.viaje_id = v.id AND vt.eliminado_at IS NULL
        AND vt.estado <> 'completado'
   );
