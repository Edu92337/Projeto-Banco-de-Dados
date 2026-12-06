-- Faz JOIN entre sala e reserva filtrando reservas ativas, agrupa por sala somando as horas (extract epoch / 3600)
-- e calculando a média de participantes, e usa HAVING para manter apenas salas com mais de 520 reservas.

-- sudo -u postgres psql -d reservas < 03_consultas_analiticas.sql

SELECT s.nome                                                     AS sala,
       s.tipo,
       s.capacidade,
       count(r.id)                                                AS total_reservas,
       round(sum(extract(epoch FROM r.fim - r.inicio) / 3600), 1) AS total_horas,
       round(avg(r.num_participantes), 1)                         AS media_participantes
  FROM sala s
  JOIN reserva r ON r.sala_id = s.id
 WHERE r.status = 'ATIVA'
 GROUP BY s.id, s.nome, s.tipo, s.capacidade
HAVING count(r.id) > 520
 ORDER BY total_horas DESC;


-- Agrupa reservas ativas por usuário e compara no HAVING o total individual com a média global
-- obtida por uma subconsulta que primeiro totaliza as reservas de cada usuario_id.
SELECT u.nome,
       u.perfil,
       count(r.id) AS total_reservas
  FROM usuario u
  JOIN reserva r ON r.usuario_id = u.id
 WHERE r.status = 'ATIVA'
 GROUP BY u.id, u.nome, u.perfil
HAVING count(r.id) > (
    SELECT avg(qtd)
      FROM (
          SELECT count(*) AS qtd
            FROM reserva
           WHERE status = 'ATIVA'
           GROUP BY usuario_id
      ) sub
)
 ORDER BY total_reservas DESC, u.nome;


-- Agrega reservas e horas ativas por sala e aplica RANK() particionada por s.tipo,
-- gerando rankings separados para salas comuns e laboratórios ordenados pelo tempo reservado.
SELECT s.tipo,
       s.nome                                                     AS sala,
       count(r.id)                                                AS reservas_ativas,
       round(sum(extract(epoch FROM r.fim - r.inicio) / 3600), 1) AS horas_reservadas,
       RANK() OVER (
           PARTITION BY s.tipo
           ORDER BY sum(extract(epoch FROM r.fim - r.inicio)) DESC
       )                                                          AS posicao_no_tipo
  FROM sala s
  JOIN reserva r ON r.sala_id = s.id
 WHERE r.status = 'ATIVA'
 GROUP BY s.id, s.tipo, s.nome
 ORDER BY s.tipo, posicao_no_tipo;


-- Isola na CTE reservas_recentes as reservas dos últimos 6 meses com bloco e perfil; em seguida
-- agrupa por bloco e perfil usando count(*) FILTER para contar ativas, canceladas e calcular o percentual.
WITH reservas_recentes AS (
    SELECT s.bloco,
           u.perfil,
           r.status
      FROM reserva r
      JOIN sala s    ON s.id = r.sala_id
      JOIN usuario u ON u.id = r.usuario_id
     WHERE r.inicio >= CURRENT_DATE - interval '6 months'
)
SELECT bloco,
       perfil,
       count(*)                                     AS total_reservas,
       count(*) FILTER (WHERE status = 'ATIVA')     AS ativas,
       count(*) FILTER (WHERE status = 'CANCELADA') AS canceladas,
       round(
           count(*) FILTER (WHERE status = 'CANCELADA') * 100.0 / count(*),
           1
       )                                            AS taxa_cancelamento_pct
  FROM reservas_recentes
 GROUP BY bloco, perfil
 ORDER BY taxa_cancelamento_pct DESC, bloco;


-- A CTE uso_por_sala pré-agrega reservas e horas ativas por sala_id; a consulta principal faz LEFT JOIN
-- a partir de recurso (mantendo recursos sem vínculo) e aplica DENSE_RANK() pelo total de horas nas salas.
WITH uso_por_sala AS (
    SELECT sala_id,
           count(*)                                               AS reservas_ativas,
           round(sum(extract(epoch FROM fim - inicio) / 3600), 1) AS horas_reservadas
      FROM reserva
     WHERE status = 'ATIVA'
     GROUP BY sala_id
)
SELECT rec.nome                             AS recurso,
       count(DISTINCT sr.sala_id)           AS qtd_salas,
       COALESCE(sum(sr.quantidade), 0)      AS total_equipamentos,
       COALESCE(sum(u.reservas_ativas), 0)  AS reservas_nas_salas,
       COALESCE(sum(u.horas_reservadas), 0) AS horas_nas_salas,
       DENSE_RANK() OVER (
           ORDER BY COALESCE(sum(u.horas_reservadas), 0) DESC
       )                                    AS ranking_demanda
  FROM recurso rec
  LEFT JOIN sala_recurso sr ON sr.recurso_id = rec.id
  LEFT JOIN uso_por_sala u  ON u.sala_id = sr.sala_id
 GROUP BY rec.id, rec.nome
 ORDER BY ranking_demanda, rec.nome;
