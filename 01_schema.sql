SET timezone = 'America/Fortaleza';

-- Habilita os operadores '=' e '&&' no índice GiST da constraint sem_conflito.
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TYPE perfil_usuario AS ENUM ('ALUNO', 'PROFESSOR', 'ADMIN');
CREATE TYPE tipo_sala      AS ENUM ('SALA', 'LABORATORIO');
CREATE TYPE status_reserva AS ENUM ('ATIVA', 'CANCELADA');
CREATE TYPE operacao_log   AS ENUM ('INSERT', 'UPDATE', 'CANCELAMENTO');

-- Usuários do sistema.
CREATE TABLE usuario (
    id        SERIAL PRIMARY KEY,
    nome      TEXT NOT NULL,
    email     TEXT NOT NULL UNIQUE,
    perfil    perfil_usuario NOT NULL DEFAULT 'ALUNO',
    criado_em TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Salas e laboratórios disponíveis para reserva.
CREATE TABLE sala (
    id         SERIAL PRIMARY KEY,
    nome       TEXT NOT NULL UNIQUE,
    tipo       tipo_sala NOT NULL,
    capacidade INTEGER NOT NULL CHECK (capacidade > 0),
    bloco      TEXT,
    ativa      BOOLEAN NOT NULL DEFAULT true
);

-- Equipamentos e recursos vinculáveis às salas.
CREATE TABLE recurso (
    id   SERIAL PRIMARY KEY,
    nome TEXT NOT NULL UNIQUE
);

-- Relacionamento N:N entre salas e recursos com suas respectivas quantidades.
CREATE TABLE sala_recurso (
    sala_id    INTEGER NOT NULL REFERENCES sala(id) ON DELETE CASCADE,
    recurso_id INTEGER NOT NULL REFERENCES recurso(id) ON DELETE RESTRICT,
    quantidade INTEGER NOT NULL CHECK (quantidade > 0),
    PRIMARY KEY (sala_id, recurso_id)
);

-- Reservas realizadas; a constraint sem_conflito impede sobreposição de horários ativos na mesma sala.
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

    CONSTRAINT periodo_valido CHECK (fim > inicio),
    CONSTRAINT sem_conflito EXCLUDE USING gist
        (sala_id WITH =, tstzrange(inicio, fim) WITH &&)
        WHERE (status = 'ATIVA')
);

-- Histórico de auditoria das operações em reserva (sem FK para preservar os logs).
CREATE TABLE log_reserva (
    id            SERIAL PRIMARY KEY,
    reserva_id    INTEGER NOT NULL,
    operacao      operacao_log NOT NULL,
    usuario_id    INTEGER NOT NULL,
    sala_id       INTEGER NOT NULL,
    inicio        TIMESTAMPTZ NOT NULL,
    fim           TIMESTAMPTZ NOT NULL,
    status        status_reserva NOT NULL,
    usuario_banco TEXT NOT NULL DEFAULT session_user,
    em            TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Identifica a operação via TG_OP e pela transição de status (ATIVA -> CANCELADA vira CANCELAMENTO)
-- e insere o estado atual do registro (NEW) na tabela log_reserva.
CREATE FUNCTION trg_auditoria() RETURNS trigger AS $$
DECLARE
    op operacao_log;
BEGIN
    IF TG_OP = 'INSERT' THEN
        op := 'INSERT';
    ELSIF OLD.status = 'ATIVA' AND NEW.status = 'CANCELADA' THEN
        op := 'CANCELAMENTO';
    ELSE
        op := 'UPDATE';
    END IF;

    INSERT INTO log_reserva (reserva_id, operacao, usuario_id, sala_id, inicio, fim, status)
    VALUES (NEW.id, op, NEW.usuario_id, NEW.sala_id, NEW.inicio, NEW.fim, NEW.status);

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER auditoria
AFTER INSERT OR UPDATE ON reserva
FOR EACH ROW EXECUTE FUNCTION trg_auditoria();

-- Bloqueia reservas com duração acima de 4 horas via RAISE EXCEPTION e, quando a reserva é ATIVA e futura,
-- conta quantas reservas futuras ativas o usuário já possui (ignorando o próprio id) para barrar a partir de 3.
CREATE FUNCTION trg_regras_reserva() RETURNS trigger AS $$
DECLARE
    qtd INTEGER;
BEGIN
    IF NEW.fim - NEW.inicio > interval '4 hours' THEN
        RAISE EXCEPTION 'A reserva não pode durar mais de 4 horas';
    END IF;

    IF NEW.status = 'ATIVA' AND NEW.inicio > now() THEN
        SELECT count(*) INTO qtd
          FROM reserva
         WHERE usuario_id = NEW.usuario_id
           AND status = 'ATIVA'
           AND inicio > now()
           AND id <> NEW.id;

        IF qtd >= 3 THEN
            RAISE EXCEPTION 'O usuário já possui 3 reservas ativas futuras';
        END IF;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER regras
BEFORE INSERT OR UPDATE ON reserva
FOR EACH ROW EXECUTE FUNCTION trg_regras_reserva();

-- Verifica existência de usuário e sala, valida status ativo, intervalo, data futura e capacidade,
-- insere na tabela reserva retornando o id gerado e captura exclusion_violation para sinalizar conflito de horário.
CREATE FUNCTION criar_reserva(
    p_usuario_id    INTEGER,
    p_sala_id       INTEGER,
    p_inicio        TIMESTAMPTZ,
    p_fim           TIMESTAMPTZ,
    p_participantes INTEGER,
    p_finalidade    TEXT
) RETURNS INTEGER AS $$
DECLARE
    v_capacidade INTEGER;
    v_ativa      BOOLEAN;
    v_id         INTEGER;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM usuario WHERE id = p_usuario_id) THEN
        RAISE EXCEPTION 'Usuário % não existe', p_usuario_id;
    END IF;

    SELECT capacidade, ativa INTO v_capacidade, v_ativa
      FROM sala WHERE id = p_sala_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sala % não existe', p_sala_id;
    END IF;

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

    INSERT INTO reserva (usuario_id, sala_id, inicio, fim, num_participantes, finalidade)
    VALUES (p_usuario_id, p_sala_id, p_inicio, p_fim, p_participantes, p_finalidade)
    RETURNING id INTO v_id;

    RETURN v_id;

EXCEPTION
    WHEN exclusion_violation THEN
        RAISE EXCEPTION 'A sala já está reservada neste horário';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Busca dono e status da reserva informada, valida existência, titularidade e se já não está cancelada,
-- e atualiza o status para 'CANCELADA' (o que dispara o trigger de auditoria).
CREATE FUNCTION cancelar_reserva(
    p_reserva_id INTEGER,
    p_usuario_id INTEGER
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

    UPDATE reserva SET status = 'CANCELADA' WHERE id = p_reserva_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Normaliza p_mes para o dia 1 via date_trunc, calcula os dias do mês, soma as horas das reservas ATIVAS
-- iniciadas no período (extract epoch / 3600) e retorna o percentual sobre (dias * 12h) com 1 casa decimal.
CREATE FUNCTION taxa_ocupacao(p_sala_id INTEGER, p_mes DATE) RETURNS NUMERIC AS $$
DECLARE
    v_inicio DATE := date_trunc('month', p_mes)::date;
    v_dias   INTEGER;
    v_horas  NUMERIC;
BEGIN
    v_dias := (v_inicio + interval '1 month')::date - v_inicio;

    SELECT COALESCE(sum(extract(epoch FROM fim - inicio) / 3600), 0) INTO v_horas
      FROM reserva
     WHERE sala_id = p_sala_id
       AND status = 'ATIVA'
       AND inicio >= v_inicio
       AND inicio < v_inicio + interval '1 month';

    RETURN round(v_horas * 100 / (v_dias * 12), 1);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Exibe as reservas ativas com nome da sala, data, horários, solicitante e finalidade.
CREATE VIEW v_agenda_dia AS
SELECT r.sala_id,
       s.nome         AS sala_nome,
       r.inicio::date AS dia,
       r.inicio,
       r.fim,
       u.nome         AS usuario_nome,
       r.finalidade
  FROM reserva r
  JOIN sala s    ON s.id = r.sala_id
  JOIN usuario u ON u.id = r.usuario_id
 WHERE r.status = 'ATIVA';

-- Lista o histórico completo de reservas (ativas e canceladas) de cada usuário.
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

-- Pré-calcula as horas reservadas e a taxa de ocupação de cada sala por mês.
CREATE MATERIALIZED VIEW mv_ocupacao_mensal AS
SELECT r.sala_id,
       s.nome AS sala_nome,
       date_trunc('month', r.inicio)::date AS mes,
       round(sum(extract(epoch FROM r.fim - r.inicio) / 3600), 1) AS horas_reservadas,
       taxa_ocupacao(r.sala_id, date_trunc('month', r.inicio)::date) AS taxa_ocupacao
  FROM reserva r
  JOIN sala s ON s.id = r.sala_id
 WHERE r.status = 'ATIVA'
 GROUP BY r.sala_id, s.nome, date_trunc('month', r.inicio)::date;

-- Role da aplicação restrita à leitura das views e execução das functions.
CREATE ROLE app_reservas LOGIN PASSWORD 'trocar_senha';

GRANT SELECT ON v_agenda_dia, v_reservas_usuario, mv_ocupacao_mensal TO app_reservas;

GRANT EXECUTE ON FUNCTION
    criar_reserva(INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, INTEGER, TEXT),
    cancelar_reserva(INTEGER, INTEGER),
    taxa_ocupacao(INTEGER, DATE)
TO app_reservas;
