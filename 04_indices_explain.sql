-- Atualiza as estatísticas da tabela reserva para o planejador antes da medição inicial.
-- sudo -u postgres psql -d reservas < 04_indices_explain.sql


ANALYZE reserva;

-- Mede o plano e o tempo real (ANTES dos índices) buscando todas as reservas ativas do usuário 10;
-- sem índice em usuario_id, o PostgreSQL percorre a tabela inteira via Seq Scan.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, sala_id, inicio, fim, status
  FROM reserva
 WHERE usuario_id = 10
   AND status = 'ATIVA'
 ORDER BY inicio DESC;

-- Mede o plano e o tempo real (ANTES dos índices) contando reservas ativas dos últimos 30 dias por sala;
-- sem índice em inicio, o PostgreSQL lê todas as linhas de reserva e descarta as fora do período.
EXPLAIN (ANALYZE, BUFFERS)
SELECT sala_id, count(*) AS total_reservas
  FROM reserva
 WHERE status = 'ATIVA'
   AND inicio >= CURRENT_DATE - interval '30 days'
   AND inicio < CURRENT_DATE
 GROUP BY sala_id
 ORDER BY total_reservas DESC;

-- Cria índice B-tree composto em (usuario_id, status, inicio) para localizar diretamente
-- as reservas ativas de um usuário filtradas por período.
CREATE INDEX idx_reserva_usuario_status_inicio
    ON reserva (usuario_id, status, inicio);

-- Cria índice B-tree parcial em (inicio) apenas para linhas com status = 'ATIVA',
-- reduzindo o tamanho do índice e acelerando consultas por janela de datas.
CREATE INDEX idx_reserva_inicio_ativa
    ON reserva (inicio)
 WHERE status = 'ATIVA';

-- Atualiza as estatísticas do planejador após a criação dos índices.
ANALYZE reserva;

-- Reexecuta a primeira consulta (DEPOIS do índice 1) para comparar a troca de Seq Scan
-- para Bitmap Index Scan / Index Scan usando idx_reserva_usuario_status_inicio.
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, sala_id, inicio, fim, status
  FROM reserva
 WHERE usuario_id = 10
   AND status = 'ATIVA'
 ORDER BY inicio DESC;

-- Reexecuta a segunda consulta (DEPOIS do índice 2) para comparar o uso do índice parcial
-- idx_reserva_inicio_ativa e a redução nos blocos lidos e no tempo de execução.
EXPLAIN (ANALYZE, BUFFERS)
SELECT sala_id, count(*) AS total_reservas
  FROM reserva
 WHERE status = 'ATIVA'
   AND inicio >= CURRENT_DATE - interval '30 days'
   AND inicio < CURRENT_DATE
 GROUP BY sala_id
 ORDER BY total_reservas DESC;
