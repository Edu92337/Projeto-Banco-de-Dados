-- =====================================================================
-- Sistema de Reserva de Salas e Laboratórios (PostgreSQL)
-- =====================================================================
-- Este script cria TODO o banco: tipos, tabelas, regras (triggers),
-- functions, views e a role da aplicação.
--
-- A ideia do projeto: a aplicação Python é só uma "casca". Toda regra de
-- negócio (conflito de horário, capacidade, limite de reservas, duração
-- máxima) fica AQUI, no banco.
--
-- Como rodar (uma vez, em um banco vazio):
--     psql -d reservas -f 01_schema.sql
-- Para rodar de novo, apague e recrie o banco (DROP DATABASE / CREATE DATABASE).
-- =====================================================================

-- Fuso horário da sessão (João Pessoa). Faz o ::date e o date_trunc
-- usarem o dia local, e não o dia em UTC.
SET timezone = 'America/Fortaleza';

-- Extensão necessária para o EXCLUDE da tabela reserva: ela permite usar
-- o operador "=" (igualdade) junto com "&&" (sobreposição) em um índice GiST.
CREATE EXTENSION IF NOT EXISTS btree_gist;


-- =====================================================================
-- 1) TIPOS ENUM
-- Um ENUM só aceita os valores listados. Evita "lixo" nas colunas e
-- cumpre o requisito de ter pelo menos um DOMAIN ou ENUM.
-- =====================================================================
CREATE TYPE perfil_usuario AS ENUM ('ALUNO', 'PROFESSOR', 'ADMIN');  -- quem é o usuário
CREATE TYPE tipo_sala      AS ENUM ('SALA', 'LABORATORIO');          -- tipo do espaço
CREATE TYPE status_reserva AS ENUM ('ATIVA', 'CANCELADA');          -- situação da reserva
CREATE TYPE operacao_log   AS ENUM ('INSERT', 'UPDATE', 'CANCELAMENTO'); -- o que foi feito (auditoria)


-- =====================================================================
-- 2) TABELAS
-- SERIAL = inteiro que se auto-incrementa (gera o id sozinho).
-- NOT NULL = obrigatório. UNIQUE = não pode repetir. CHECK = condição.
-- REFERENCES = chave estrangeira (FK).
-- =====================================================================

-- Pessoas que fazem reservas.
CREATE TABLE usuario (
    id        SERIAL PRIMARY KEY,
    nome      TEXT NOT NULL,
    email     TEXT NOT NULL UNIQUE,                       -- um e-mail por usuário
    perfil    perfil_usuario NOT NULL DEFAULT 'ALUNO',
    criado_em TIMESTAMPTZ NOT NULL DEFAULT now()          -- preenchido automaticamente
);

-- Espaços que podem ser reservados (salas e laboratórios).
CREATE TABLE sala (
    id         SERIAL PRIMARY KEY,
    nome       TEXT NOT NULL UNIQUE,
    tipo       tipo_sala NOT NULL,
    capacidade INTEGER NOT NULL CHECK (capacidade > 0),   -- não existe sala com 0 lugares
    bloco      TEXT,
    ativa      BOOLEAN NOT NULL DEFAULT true              -- false = sala fora de uso (não se apaga)
);

-- Equipamentos possíveis (projetor, computadores, etc.).
CREATE TABLE recurso (
    id   SERIAL PRIMARY KEY,
    nome TEXT NOT NULL UNIQUE
);

-- Relação N:N entre sala e recurso (uma sala tem vários recursos e um
-- recurso existe em várias salas). "quantidade" depende do par inteiro.
--   ON DELETE CASCADE : apagou a sala -> os vínculos dela somem junto.
--   ON DELETE RESTRICT: não deixa apagar um recurso que ainda está em uso.
CREATE TABLE sala_recurso (
    sala_id    INTEGER NOT NULL REFERENCES sala(id) ON DELETE CASCADE,
    recurso_id INTEGER NOT NULL REFERENCES recurso(id) ON DELETE RESTRICT,
    quantidade INTEGER NOT NULL CHECK (quantidade > 0),
    PRIMARY KEY (sala_id, recurso_id)                     -- chave composta: o par não repete
);

-- A reserva em si.
--   ON DELETE RESTRICT nas duas FKs: preserva o histórico. Usuário ou sala
--   com reservas não podem ser apagados (a sala vira ativa = false).
CREATE TABLE reserva (
    id                SERIAL PRIMARY KEY,
    usuario_id        INTEGER NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    sala_id           INTEGER NOT NULL REFERENCES sala(id) ON DELETE RESTRICT,
    inicio            TIMESTAMPTZ NOT NULL,
    fim               TIMESTAMPTZ NOT NULL,
    num_participantes INTEGER NOT NULL CHECK (num_participantes > 0),
    status            status_reserva NOT NULL DEFAULT 'ATIVA',
    finalidade        TEXT,
    criada_em         TIMESTAMPTZ NOT NULL DEFAULT now(),

    -- O fim tem que ser depois do início.
    CONSTRAINT periodo_valido CHECK (fim > inicio),

    -- REGRA PRINCIPAL: impede duas reservas ATIVAS que se sobreponham na
    -- mesma sala. Lê-se: "não podem existir duas linhas com o MESMO sala_id
    -- (=) e intervalos de tempo que se SOBREPÕEM (&&)". Reservas CANCELADAS
    -- ficam de fora (WHERE), então o horário volta a ficar livre.
    -- Mesmo com dois usuários ao mesmo tempo, o banco só aceita um.
    CONSTRAINT sem_conflito EXCLUDE USING gist
        (sala_id WITH =, tstzrange(inicio, fim) WITH &&)
        WHERE (status = 'ATIVA')
);

-- Histórico de tudo que aconteceu com as reservas (preenchido pelo trigger
-- de auditoria). NÃO tem FK de propósito: o log deve continuar existindo
-- mesmo se a reserva for apagada um dia.
CREATE TABLE log_reserva (
    id            SERIAL PRIMARY KEY,
    reserva_id    INTEGER NOT NULL,
    operacao      operacao_log NOT NULL,
    usuario_id    INTEGER NOT NULL,
    sala_id       INTEGER NOT NULL,
    inicio        TIMESTAMPTZ NOT NULL,
    fim           TIMESTAMPTZ NOT NULL,
    status        status_reserva NOT NULL,
    usuario_banco TEXT NOT NULL DEFAULT session_user,     -- quem estava conectado no banco
    em            TIMESTAMPTZ NOT NULL DEFAULT now()      -- quando aconteceu
);


-- =====================================================================
-- 3) TRIGGER (a): AUDITORIA
-- Um trigger é uma função que o banco executa automaticamente quando
-- acontece INSERT/UPDATE/DELETE em uma tabela.
-- Este grava uma linha em log_reserva a cada inserção, alteração e
-- cancelamento de reserva.
-- =====================================================================
CREATE FUNCTION trg_auditoria() RETURNS trigger AS $$
DECLARE
    op operacao_log;   -- guarda qual operação vamos registrar
BEGIN
    -- NEW = a linha depois da mudança; OLD = a linha antes (só existe no UPDATE).
    -- TG_OP diz qual comando disparou o trigger.
    IF TG_OP = 'INSERT' THEN
        op := 'INSERT';
    ELSIF OLD.status = 'ATIVA' AND NEW.status = 'CANCELADA' THEN
        op := 'CANCELAMENTO';          -- mudou de ATIVA para CANCELADA
    ELSE
        op := 'UPDATE';                -- qualquer outra alteração
    END IF;

    -- Grava o "retrato" da reserva neste momento.
    INSERT INTO log_reserva (reserva_id, operacao, usuario_id, sala_id, inicio, fim, status)
    VALUES (NEW.id, op, NEW.usuario_id, NEW.sala_id, NEW.inicio, NEW.fim, NEW.status);

    RETURN NEW;   -- em trigger AFTER o retorno é ignorado, mas é obrigatório retornar algo
END;
$$ LANGUAGE plpgsql;

-- AFTER: roda depois que a reserva já foi gravada (assim o id já existe).
-- FOR EACH ROW: uma vez para cada linha afetada.
CREATE TRIGGER auditoria
AFTER INSERT OR UPDATE ON reserva
FOR EACH ROW EXECUTE FUNCTION trg_auditoria();


-- =====================================================================
-- 4) TRIGGER (b): REGRAS DE NEGÓCIO
-- Duas regras:
--   * a reserva não pode durar mais de 4 horas;
--   * cada usuário pode ter no máximo 3 reservas ativas no futuro.
-- RAISE EXCEPTION cancela a operação e devolve a mensagem para quem chamou
-- (a aplicação só repassa essa mensagem ao usuário).
-- =====================================================================
CREATE FUNCTION trg_regras_reserva() RETURNS trigger AS $$
DECLARE
    qtd INTEGER;   -- quantas reservas futuras ativas o usuário já tem
BEGIN
    -- Regra 1: duração máxima.
    IF NEW.fim - NEW.inicio > interval '4 hours' THEN
        RAISE EXCEPTION 'A reserva não pode durar mais de 4 horas';
    END IF;

    -- Regra 2: limite de reservas futuras. Só vale para reservas que serão
    -- ATIVAS e que ainda vão acontecer (assim o histórico antigo não conta).
    IF NEW.status = 'ATIVA' AND NEW.inicio > now() THEN
        SELECT count(*) INTO qtd
          FROM reserva
         WHERE usuario_id = NEW.usuario_id
           AND status = 'ATIVA'
           AND inicio > now()
           AND id <> NEW.id;       -- não conta a própria linha (importante no UPDATE)

        IF qtd >= 3 THEN
            RAISE EXCEPTION 'O usuário já possui 3 reservas ativas futuras';
        END IF;
    END IF;

    RETURN NEW;   -- em trigger BEFORE, devolver NEW significa "pode gravar"
END;
$$ LANGUAGE plpgsql;

-- BEFORE: roda ANTES de gravar, por isso consegue barrar a operação.
CREATE TRIGGER regras
BEFORE INSERT OR UPDATE ON reserva
FOR EACH ROW EXECUTE FUNCTION trg_regras_reserva();


-- =====================================================================
-- 5) FUNCTIONS CHAMADAS PELA APLICAÇÃO
-- SECURITY DEFINER = a function roda com os direitos de quem a CRIOU (o
-- dono), e não de quem a chama. É isso que permite a role app_reservas
-- reservar sem ter acesso direto às tabelas.
-- Cada function roda dentro de uma transação: se der erro, nada é gravado.
-- =====================================================================

-- ---------------------------------------------------------------------
-- criar_reserva: valida tudo e insere a reserva. Devolve o id criado.
-- ---------------------------------------------------------------------
CREATE FUNCTION criar_reserva(
    p_usuario_id    INTEGER,       -- quem está reservando
    p_sala_id       INTEGER,       -- qual sala
    p_inicio        TIMESTAMPTZ,   -- começo
    p_fim           TIMESTAMPTZ,   -- término
    p_participantes INTEGER,       -- quantas pessoas
    p_finalidade    TEXT           -- para quê (pode ser nulo)
) RETURNS INTEGER AS $$
DECLARE
    v_capacidade INTEGER;
    v_ativa      BOOLEAN;
    v_id         INTEGER;
BEGIN
    -- O usuário existe?
    IF NOT EXISTS (SELECT 1 FROM usuario WHERE id = p_usuario_id) THEN
        RAISE EXCEPTION 'Usuário % não existe', p_usuario_id;
    END IF;

    -- A sala existe? Guarda capacidade e situação nas variáveis.
    -- FOUND é uma variável automática: true se o SELECT achou uma linha.
    SELECT capacidade, ativa INTO v_capacidade, v_ativa
      FROM sala WHERE id = p_sala_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sala % não existe', p_sala_id;
    END IF;

    -- Validações de negócio, uma a uma, cada uma com mensagem clara.
    IF NOT v_ativa THEN
        RAISE EXCEPTION 'A sala está desativada';
    END IF;
    IF p_fim <= p_inicio THEN
        RAISE EXCEPTION 'O horário de fim deve ser depois do início';
    END IF;
    IF p_inicio < now() THEN
        RAISE EXCEPTION 'Não é possível reservar no passado';
    END IF;
    IF p_participantes < 1 THEN
        RAISE EXCEPTION 'O número de participantes deve ser maior que zero';
    END IF;
    IF p_participantes > v_capacidade THEN
        RAISE EXCEPTION 'A sala comporta no máximo % pessoas', v_capacidade;
    END IF;

    -- Tudo certo: insere. Aqui disparam os triggers (regras de 4h e de 3
    -- reservas) e o EXCLUDE (conflito de horário).
    INSERT INTO reserva (usuario_id, sala_id, inicio, fim, num_participantes, finalidade)
    VALUES (p_usuario_id, p_sala_id, p_inicio, p_fim, p_participantes, p_finalidade)
    RETURNING id INTO v_id;     -- pega o id gerado

    RETURN v_id;

-- Se o EXCLUDE barrar o insert (sala já ocupada), troca a mensagem técnica
-- do PostgreSQL por uma mensagem clara.
EXCEPTION
    WHEN exclusion_violation THEN
        RAISE EXCEPTION 'A sala já está reservada neste horário';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ---------------------------------------------------------------------
-- cancelar_reserva: marca a reserva como CANCELADA (não apaga a linha,
-- para manter o histórico). Só o dono da reserva pode cancelar.
-- ---------------------------------------------------------------------
CREATE FUNCTION cancelar_reserva(
    p_reserva_id INTEGER,   -- qual reserva
    p_usuario_id INTEGER    -- quem está pedindo o cancelamento
) RETURNS void AS $$
DECLARE
    v_dono   INTEGER;
    v_status status_reserva;
BEGIN
    SELECT usuario_id, status INTO v_dono, v_status
      FROM reserva WHERE id = p_reserva_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reserva % não existe', p_reserva_id;
    END IF;
    IF v_dono <> p_usuario_id THEN
        RAISE EXCEPTION 'Somente quem fez a reserva pode cancelá-la';
    END IF;
    IF v_status = 'CANCELADA' THEN
        RAISE EXCEPTION 'A reserva já está cancelada';
    END IF;

    -- O trigger de auditoria registra este UPDATE como CANCELAMENTO.
    UPDATE reserva SET status = 'CANCELADA' WHERE id = p_reserva_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ---------------------------------------------------------------------
-- taxa_ocupacao: percentual de ocupação de uma sala em um mês.
--   taxa = horas reservadas / horas disponíveis * 100
-- Considera 12 horas disponíveis por dia (ex.: 08h às 20h).
-- ---------------------------------------------------------------------
CREATE FUNCTION taxa_ocupacao(p_sala_id INTEGER, p_mes DATE) RETURNS NUMERIC AS $$
DECLARE
    -- date_trunc('month', ...) leva qualquer dia para o dia 1 do mês.
    v_inicio DATE := date_trunc('month', p_mes)::date;
    v_dias   INTEGER;   -- quantos dias o mês tem
    v_horas  NUMERIC;   -- soma das horas reservadas
BEGIN
    -- Dias do mês = (dia 1 do mês seguinte) - (dia 1 deste mês).
    v_dias := (v_inicio + interval '1 month')::date - v_inicio;

    -- Soma a duração (em horas) das reservas ATIVAS que começam no mês.
    -- extract(epoch ...) converte o intervalo em segundos; dividir por 3600 dá horas.
    -- COALESCE troca NULL (mês sem reservas) por 0.
    SELECT COALESCE(sum(extract(epoch FROM fim - inicio) / 3600), 0) INTO v_horas
      FROM reserva
     WHERE sala_id = p_sala_id
       AND status = 'ATIVA'
       AND inicio >= v_inicio
       AND inicio < v_inicio + interval '1 month';

    RETURN round(v_horas * 100 / (v_dias * 12), 1);   -- 1 casa decimal
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- =====================================================================
-- 6) VIEWS
-- Uma view é uma consulta salva com nome, usada como se fosse uma tabela.
-- A aplicação lê as views e nunca as tabelas diretamente.
-- =====================================================================

-- Agenda: reservas ATIVAS com os nomes da sala e do usuário. A aplicação
-- filtra por sala_id e dia. (inicio::date = só a data do início.)
CREATE VIEW v_agenda_dia AS
SELECT r.sala_id,
       s.nome         AS sala_nome,
       r.inicio::date AS dia,
       r.inicio,
       r.fim,
       u.nome         AS usuario_nome,
       r.finalidade
  FROM reserva r
  JOIN sala s    ON s.id = r.sala_id       -- traz o nome da sala
  JOIN usuario u ON u.id = r.usuario_id    -- traz o nome do usuário
 WHERE r.status = 'ATIVA';

-- Todas as reservas de cada usuário (ativas e canceladas), com o nome da sala.
CREATE VIEW v_reservas_usuario AS
SELECT u.id   AS usuario_id,
       u.nome AS usuario_nome,
       r.id   AS reserva_id,
       s.nome AS sala_nome,
       r.inicio,
       r.fim,
       r.status
  FROM reserva r
  JOIN usuario u ON u.id = r.usuario_id
  JOIN sala s    ON s.id = r.sala_id;

-- Materialized view = view que GUARDA o resultado (como uma tabela pronta),
-- então é rápida de consultar. Precisa ser atualizada com:
--     REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;
-- Uma linha por (sala, mês) com as horas reservadas e o percentual de ocupação.
CREATE MATERIALIZED VIEW mv_ocupacao_mensal AS
SELECT r.sala_id,
       s.nome AS sala_nome,
       date_trunc('month', r.inicio)::date AS mes,                          -- dia 1 do mês
       round(sum(extract(epoch FROM r.fim - r.inicio) / 3600), 1) AS horas_reservadas,
       taxa_ocupacao(r.sala_id, date_trunc('month', r.inicio)::date) AS taxa_ocupacao
  FROM reserva r
  JOIN sala s ON s.id = r.sala_id
 WHERE r.status = 'ATIVA'
 GROUP BY r.sala_id, s.nome, date_trunc('month', r.inicio)::date;           -- agrupa por sala e mês


-- =====================================================================
-- 7) SEGURANÇA
-- A role da aplicação só pode: executar as 3 functions e ler as views.
-- Ela NÃO tem acesso direto às tabelas (SELECT * FROM reserva dá erro
-- "permission denied"). Assim, a aplicação não consegue burlar as regras.
-- TROQUE a senha antes de entregar/usar de verdade.
-- =====================================================================
CREATE ROLE app_reservas LOGIN PASSWORD 'trocar_senha';

-- Permissão de leitura apenas nas views.
GRANT SELECT ON v_agenda_dia, v_reservas_usuario, mv_ocupacao_mensal TO app_reservas;

-- Permissão de execução apenas nas functions (a assinatura identifica cada uma).
GRANT EXECUTE ON FUNCTION
    criar_reserva(INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, INTEGER, TEXT),
    cancelar_reserva(INTEGER, INTEGER),
    taxa_ocupacao(INTEGER, DATE)
TO app_reservas;
