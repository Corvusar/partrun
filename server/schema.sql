CREATE TABLE IF NOT EXISTS accounts (
    id uuid PRIMARY KEY,
    recovery_hash bytea NOT NULL
);

CREATE TABLE IF NOT EXISTS sessions (
    token_hash bytea PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS sessions_expiry ON sessions (expires_at);

-- A new recovery key that waits to be read back. The account's own key works until then, and this one never signs in.
CREATE TABLE IF NOT EXISTS recovery_changes (
    account_id uuid PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    recovery_hash bytea NOT NULL,
    expires_at timestamptz NOT NULL
);

CREATE TABLE IF NOT EXISTS parts (
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    id text NOT NULL,
    name text NOT NULL,
    code text NOT NULL,
    spec text NOT NULL,
    PRIMARY KEY (account_id, id)
);

CREATE TABLE IF NOT EXISTS requirements (
    account_id uuid NOT NULL,
    part_id text NOT NULL,
    project text NOT NULL,
    quantity integer NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (account_id, part_id, project),
    FOREIGN KEY (account_id, part_id) REFERENCES parts(account_id, id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS purchases (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    part_id text NOT NULL,
    quantity integer NOT NULL CHECK (quantity BETWEEN 1 AND 999),
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, part_id) REFERENCES parts(account_id, id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS purchases_by_part ON purchases (account_id, part_id);

-- Additive migration. The prototype tables above remain available for rollback.
CREATE TABLE IF NOT EXISTS ledger_workspaces (
    account_id uuid PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    cursor bigint NOT NULL DEFAULT 0 CHECK (cursor >= 0)
);

CREATE TABLE IF NOT EXISTS projects (
    account_id uuid REFERENCES ledger_workspaces ON DELETE CASCADE,
    id uuid NOT NULL,
    name text NOT NULL,
    PRIMARY KEY (account_id, id),
    UNIQUE (account_id, name)
);

CREATE TABLE IF NOT EXISTS demand (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    project_id uuid NOT NULL,
    part_id text NOT NULL,
    quantity numeric(18,6) NOT NULL CHECK (quantity >= 0),
    revision integer NOT NULL CHECK (revision > 0),
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, project_id) REFERENCES projects ON DELETE CASCADE,
    FOREIGN KEY (account_id, part_id) REFERENCES parts ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS proposals (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    line_id uuid NOT NULL,
    part_id text NOT NULL,
    quantity numeric(18,6) NOT NULL CHECK (quantity >= 0),
    base_revision integer NOT NULL,
    approved_by uuid,
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, line_id) REFERENCES demand ON DELETE CASCADE,
    FOREIGN KEY (account_id, part_id) REFERENCES parts ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS purchase_orders (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    line_id uuid NOT NULL,
    part_id text NOT NULL,
    quantity numeric(18,6) NOT NULL CHECK (quantity > 0),
    cancelled boolean NOT NULL DEFAULT false,
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, line_id) REFERENCES demand ON DELETE CASCADE,
    FOREIGN KEY (account_id, part_id) REFERENCES parts ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS receipts (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    part_id text NOT NULL,
    order_id uuid,
    quantity numeric(18,6) NOT NULL CHECK (quantity > 0),
    review boolean NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, order_id) REFERENCES purchase_orders ON DELETE CASCADE,
    FOREIGN KEY (account_id, part_id) REFERENCES parts ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS receipts_order ON receipts(account_id, order_id);

-- A receipt creates exactly one inbound movement, keyed by its receipt ID.
CREATE TABLE IF NOT EXISTS stock_movements (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    quantity numeric(18,6) NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, id) REFERENCES receipts ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS allocations (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    receipt_id uuid NOT NULL,
    line_id uuid NOT NULL,
    quantity numeric(18,6) NOT NULL CHECK (quantity >= 0),
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, receipt_id) REFERENCES receipts ON DELETE CASCADE,
    FOREIGN KEY (account_id, line_id) REFERENCES demand ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS allocations_receipt ON allocations(account_id, receipt_id);
CREATE INDEX IF NOT EXISTS allocations_line ON allocations(account_id, line_id);

CREATE TABLE IF NOT EXISTS ledger_events (
    account_id uuid NOT NULL REFERENCES ledger_workspaces ON DELETE CASCADE,
    cursor bigint NOT NULL,
    command_id uuid NOT NULL,
    payload_hash bytea NOT NULL,
    event jsonb NOT NULL,
    PRIMARY KEY (account_id, cursor),
    UNIQUE (account_id, command_id)
);

ALTER TABLE parts ADD COLUMN IF NOT EXISTS metadata jsonb NOT NULL DEFAULT '{}';
ALTER TABLE demand ADD COLUMN IF NOT EXISTS reference text NOT NULL DEFAULT '';

-- [{"name", "by"}]. by is the agent that added the tag, or null for the engineer, whose tags agents can't remove.
ALTER TABLE parts ADD COLUMN IF NOT EXISTS tags jsonb NOT NULL DEFAULT '[]';
-- An estimate for one piece: {"amount", "currency", "url", "at", "by"}.
ALTER TABLE parts ADD COLUMN IF NOT EXISTS price jsonb;
-- What the whole receipt cost, when the engineer said. Added before the view below, which repeats the columns.
ALTER TABLE receipts ADD COLUMN IF NOT EXISTS paid numeric(18,4) CHECK (paid >= 0);
ALTER TABLE receipts ADD COLUMN IF NOT EXISTS currency text;

-- Preserve original receipts and inbound movements. A reversal offsets the
-- entire movement once, including any quantity received against an order.
CREATE TABLE IF NOT EXISTS receipt_reversals (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    receipt_id uuid NOT NULL,
    quantity numeric(18,6) NOT NULL CHECK (quantity < 0),
    reason text NOT NULL,
    PRIMARY KEY (account_id, id),
    UNIQUE (account_id, receipt_id),
    FOREIGN KEY (account_id, receipt_id) REFERENCES receipts ON DELETE CASCADE
);
CREATE OR REPLACE VIEW active_receipts AS
SELECT r.* FROM receipts r WHERE NOT EXISTS (
    SELECT 1 FROM receipt_reversals x WHERE x.account_id=r.account_id AND x.receipt_id=r.id
);

-- Every open order targets one demand line. A partial receipt reduces only
-- that order's remainder. A changed SKU leaves its old order unassigned.
CREATE OR REPLACE VIEW order_balances AS
SELECT o.*, CASE WHEN o.cancelled THEN 0 ELSE o.quantity - COALESCE((
    SELECT sum(r.quantity) FROM active_receipts r
    WHERE r.account_id=o.account_id AND r.order_id=o.id
),0) END AS remaining FROM purchase_orders o;

-- An allocation is what a line holds of one receipt. Its installed pieces are built in: still the
-- line's, so they are never bought again or freed, but no longer on hand.
ALTER TABLE allocations ADD COLUMN IF NOT EXISTS installed numeric(18,6) NOT NULL DEFAULT 0
    CHECK (installed >= 0 AND installed <= quantity);

-- After a part swap, installed pieces of the old part stay on the line without counting toward the new one.
CREATE OR REPLACE VIEW line_installed AS
SELECT d.account_id, d.id, COALESCE((
    SELECT sum(a.installed) FROM allocations a
    JOIN receipts r ON r.account_id=a.account_id AND r.id=a.receipt_id AND r.part_id=d.part_id
    WHERE a.account_id=d.account_id AND a.line_id=d.id
),0) AS installed FROM demand d;

-- The columns must stay as they are: an older release replaces this view when it starts after a rollback.
CREATE OR REPLACE VIEW line_balances AS
SELECT b.account_id,b.id,b.project_id,b.part_id,b.quantity,b.revision,b.reserved,b.ordered,
       greatest(0, least(b.ordered, b.quantity-b.reserved-i.installed)) AS incoming,
       greatest(0, b.quantity-b.reserved-i.installed-b.ordered) AS to_buy
FROM (
    SELECT d.account_id,d.id,d.project_id,d.part_id,d.quantity,d.revision, COALESCE((
        SELECT sum(a.quantity-a.installed) FROM allocations a
        WHERE a.account_id=d.account_id AND a.line_id=d.id
    ),0) AS reserved, COALESCE((
        SELECT sum(o.remaining) FROM order_balances o
        WHERE o.account_id=d.account_id AND o.line_id=d.id AND o.part_id=d.part_id
    ),0) AS ordered FROM demand d
) b JOIN line_installed i ON i.account_id=b.account_id AND i.id=b.id;
CREATE INDEX IF NOT EXISTS orders_line ON purchase_orders(account_id, line_id);

-- Agent tokens can read and propose. They live apart from sessions so that a
-- server rolled back to an older release refuses them instead of giving them full access.
CREATE TABLE IF NOT EXISTS agents (
    id uuid PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    name text NOT NULL,
    token_hash bytea NOT NULL UNIQUE,
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS agents_account ON agents (account_id);
-- An agent row is one connected computer. messages is the engineer's switch: while it is on, the
-- computer may collect a relay token, once.
ALTER TABLE agents ADD COLUMN IF NOT EXISTS seen_at timestamptz;
ALTER TABLE agents ADD COLUMN IF NOT EXISTS messages boolean NOT NULL DEFAULT false;

-- A proposal changes an existing line, or adds one to project_id when line_id is null.
ALTER TABLE proposals ALTER COLUMN line_id DROP NOT NULL;
ALTER TABLE proposals ALTER COLUMN part_id DROP NOT NULL;
ALTER TABLE proposals ALTER COLUMN base_revision DROP NOT NULL;
ALTER TABLE proposals ADD COLUMN IF NOT EXISTS project_id uuid;
ALTER TABLE proposals ADD COLUMN IF NOT EXISTS part jsonb;
ALTER TABLE proposals ADD COLUMN IF NOT EXISTS reference text;
ALTER TABLE proposals ADD COLUMN IF NOT EXISTS author text;
ALTER TABLE proposals ADD COLUMN IF NOT EXISTS rejected_by uuid;

-- Workstation relay. A paired host holds its own token, which reaches only the
-- /v1/bridge routes. It never reads the ledger and an older release ignores it.
CREATE TABLE IF NOT EXISTS pairings (
    code_hash bytea PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    expires_at timestamptz NOT NULL
);

-- 'computer' codes connect the CLI and agents. 'messages' codes pair a relay. Neither works as the other.
ALTER TABLE pairings ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'messages';

CREATE TABLE IF NOT EXISTS hosts (
    id uuid PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    name text NOT NULL,
    -- Cleared on revocation. The row stays so the transcript keeps its author.
    token_hash bytea UNIQUE,
    created_at timestamptz NOT NULL DEFAULT now(),
    seen_at timestamptz,
    revoked_at timestamptz
);
CREATE INDEX IF NOT EXISTS hosts_account ON hosts (account_id);
-- Null for a workstation paired with its own code.
ALTER TABLE hosts ADD COLUMN IF NOT EXISTS computer_id uuid REFERENCES agents(id) ON DELETE SET NULL;
CREATE UNIQUE INDEX IF NOT EXISTS hosts_computer ON hosts (computer_id) WHERE revoked_at IS NULL;

-- One agent thread per project. thread_id is the agent's own ID on the host.
CREATE TABLE IF NOT EXISTS bindings (
    id uuid PRIMARY KEY,
    account_id uuid NOT NULL,
    host_id uuid NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    project_id uuid NOT NULL,
    agent text NOT NULL CHECK (agent IN ('codex', 'claude')),
    thread_id text NOT NULL,
    label text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    removed_at timestamptz,
    FOREIGN KEY (account_id, project_id) REFERENCES projects(account_id, id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX IF NOT EXISTS bindings_project ON bindings (account_id, project_id) WHERE removed_at IS NULL;
CREATE INDEX IF NOT EXISTS bindings_host ON bindings (host_id) WHERE removed_at IS NULL;

-- attempt grows only when the engineer resends a message whose delivery was uncertain.
CREATE TABLE IF NOT EXISTS relay_messages (
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    id uuid NOT NULL,
    binding_id uuid NOT NULL REFERENCES bindings(id) ON DELETE CASCADE,
    body_hash bytea NOT NULL,
    text text NOT NULL,
    state text NOT NULL,
    attempt integer NOT NULL DEFAULT 1,
    turn_id text,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, id)
);
ALTER TABLE relay_messages ADD COLUMN IF NOT EXISTS photo boolean NOT NULL DEFAULT false;
CREATE INDEX IF NOT EXISTS relay_messages_open ON relay_messages (binding_id, created_at)
    WHERE state NOT IN ('completed', 'failed', 'interrupted', 'cancelled');

-- What the phone shows. event_id makes a repeated report from the host harmless.
CREATE TABLE IF NOT EXISTS relay_events (
    seq bigserial PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    event_id uuid NOT NULL,
    binding_id uuid NOT NULL REFERENCES bindings(id) ON DELETE CASCADE,
    message_id uuid,
    kind text NOT NULL,
    body jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (account_id, event_id)
);
CREATE INDEX IF NOT EXISTS relay_events_account ON relay_events (account_id, seq);

-- A deleted project keeps its row, so events and receipts still name it. Its name is free again.
ALTER TABLE projects ADD COLUMN IF NOT EXISTS deleted_at timestamptz;
ALTER TABLE projects DROP CONSTRAINT IF EXISTS projects_account_id_name_key;
CREATE UNIQUE INDEX IF NOT EXISTS projects_live_name ON projects (account_id, lower(name)) WHERE deleted_at IS NULL;

-- A photo sent with a message, metadata already stripped. Deleted once the message ends.
CREATE TABLE IF NOT EXISTS relay_photos (
    account_id uuid NOT NULL,
    message_id uuid NOT NULL,
    bytes bytea NOT NULL,
    PRIMARY KEY (account_id, message_id),
    FOREIGN KEY (account_id, message_id) REFERENCES relay_messages ON DELETE CASCADE
);

-- A question or an approval from the agent, waiting on the engineer for a few minutes.
-- open -> answered -> applied, or expired. Only the host that asked can apply the answer.
CREATE TABLE IF NOT EXISTS relay_requests (
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    id uuid NOT NULL,
    message_id uuid NOT NULL,
    binding_id uuid NOT NULL REFERENCES bindings(id) ON DELETE CASCADE,
    kind text NOT NULL CHECK (kind IN ('question', 'command', 'fileChange')),
    body jsonb NOT NULL,
    state text NOT NULL DEFAULT 'open',
    answer jsonb,
    expires_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, message_id) REFERENCES relay_messages ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS relay_requests_open ON relay_requests (binding_id) WHERE state IN ('open', 'answered');

-- Expedition: saved shops and the engineer's ordered run.
CREATE TABLE IF NOT EXISTS shops (
    account_id uuid REFERENCES ledger_workspaces ON DELETE CASCADE,
    id uuid NOT NULL,
    name text NOT NULL,
    address text NOT NULL DEFAULT '',
    latitude double precision CHECK (latitude BETWEEN -90 AND 90),
    longitude double precision CHECK (longitude BETWEEN -180 AND 180),
    note text NOT NULL DEFAULT '',
    deleted_at timestamptz,
    PRIMARY KEY (account_id, id),
    CHECK ((latitude IS NULL) = (longitude IS NULL))
);

-- One run per account, keyed by the account ID. Stops are [{shopID, partIDs, visited}] in order.
CREATE TABLE IF NOT EXISTS runs (
    account_id uuid REFERENCES ledger_workspaces ON DELETE CASCADE,
    id uuid NOT NULL,
    stops jsonb NOT NULL DEFAULT '[]',
    PRIMARY KEY (account_id, id)
);

-- A project's print and build plan, keyed by the project ID. The agent writes it whole.
-- Quantities stay on demand lines; the plan only describes plates, print specs and steps.
CREATE TABLE IF NOT EXISTS build_plans (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    revision integer NOT NULL CHECK (revision > 0),
    plan jsonb NOT NULL,
    author text,
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, id) REFERENCES projects ON DELETE CASCADE
);

-- The engineer's progress on one step, kept when the plan changes so a returning step keeps its tick.
CREATE TABLE IF NOT EXISTS build_progress (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    project_id uuid NOT NULL,
    step text NOT NULL,
    done boolean NOT NULL DEFAULT false,
    note text NOT NULL DEFAULT '',
    PRIMARY KEY (account_id, id),
    UNIQUE (account_id, project_id, step),
    FOREIGN KEY (account_id, project_id) REFERENCES projects ON DELETE CASCADE
);

-- A project's 3D model, keyed by the project ID. Stored gzipped and served as is, by its SHA-256.
CREATE TABLE IF NOT EXISTS model_bundles (
    account_id uuid NOT NULL,
    id uuid NOT NULL,
    sha256 text NOT NULL,
    size integer NOT NULL CHECK (size > 0),
    gz bytea NOT NULL,
    meshes integer NOT NULL,
    instances integer NOT NULL,
    author text,
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, id),
    FOREIGN KEY (account_id, id) REFERENCES projects ON DELETE CASCADE
);

-- When a phone said it holds this exact model. Only then may the server drop its own copy to make room.
-- A dropped copy leaves gz empty and the row in place, so the phone still knows which model it has.
ALTER TABLE model_bundles ADD COLUMN IF NOT EXISTS kept_at timestamptz;

-- New accounts of the last day, by hashed device. Older rows are deleted.
CREATE TABLE IF NOT EXISTS signups (
    device bytea,
    created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE signups DROP COLUMN IF EXISTS address;
CREATE INDEX IF NOT EXISTS signups_created ON signups (created_at);

-- How much an account has written today, so nobody can fill the disk with records.
CREATE TABLE IF NOT EXISTS daily_writes (
    account_id uuid PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    day date NOT NULL,
    bytes bigint NOT NULL
);
