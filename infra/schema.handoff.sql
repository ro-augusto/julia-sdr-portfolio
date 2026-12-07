BEGIN;

ALTER TABLE julia_demo.inbox ADD COLUMN IF NOT EXISTS conversation_id text;
ALTER TABLE julia_demo.inbox ADD COLUMN IF NOT EXISTS event_type text;
ALTER TABLE julia_demo.inbox ADD COLUMN IF NOT EXISTS decision text;

CREATE OR REPLACE FUNCTION julia_demo.apply_event(
    p_provider text, p_event_id text, p_conversation_id text, p_type text
) RETURNS text
LANGUAGE plpgsql
AS $$
DECLARE
    v_owner text;
    v_opted_out boolean;
    v_decision text;
BEGIN
    IF p_type IS NULL OR p_type NOT IN ('lead_registered', 'ai_enabled', 'human_handoff', 'message_received') THEN
        RAISE EXCEPTION 'Unsupported demo event type';
    END IF;

    INSERT INTO julia_demo.inbox (provider, event_id, conversation_id, event_type)
    VALUES (p_provider, p_event_id, p_conversation_id, p_type)
    ON CONFLICT (provider, event_id) DO NOTHING;
    IF NOT FOUND THEN
        RETURN 'duplicate';
    END IF;

    IF p_type = 'lead_registered' THEN
        INSERT INTO julia_demo.conversations (id) VALUES (p_conversation_id)
        ON CONFLICT (id) DO NOTHING;
        v_decision := 'registered';
    ELSE
        SELECT owner, opted_out INTO v_owner, v_opted_out FROM julia_demo.conversations
        WHERE id = p_conversation_id FOR UPDATE;

        IF NOT FOUND THEN
            v_decision := 'unknown_lead';
        ELSIF p_type = 'human_handoff' THEN
            UPDATE julia_demo.conversations SET owner = 'human', updated_at = now()
            WHERE id = p_conversation_id;
            v_decision := 'human_handoff';
        ELSIF v_owner = 'human' THEN
            v_decision := 'blocked_human';
        ELSIF v_opted_out THEN
            v_decision := 'blocked_opt_out';
        ELSIF p_type = 'ai_enabled' THEN
            UPDATE julia_demo.conversations SET owner = 'ai', updated_at = now()
            WHERE id = p_conversation_id;
            v_decision := 'ai_enabled';
        ELSIF v_owner <> 'ai' THEN
            v_decision := 'blocked_unassigned';
        ELSE
            INSERT INTO julia_demo.outbox (id, conversation_id)
            VALUES (p_conversation_id || ':' || p_provider || ':' || p_event_id, p_conversation_id);
            v_decision := 'queued_for_ai';
        END IF;
    END IF;

    UPDATE julia_demo.inbox SET decision = v_decision
    WHERE provider = p_provider AND event_id = p_event_id;
    RETURN v_decision;
END;
$$;

CREATE OR REPLACE FUNCTION julia_demo.run_handoff()
RETURNS jsonb
LANGUAGE plpgsql
AS $$
DECLARE
    v_id text := 'handoff-' || gen_random_uuid();
    v_decisions text[] := ARRAY[]::text[];
    e record;
    v_owner text;
    v_inbox integer;
    v_outbox integer;
BEGIN
    FOR e IN SELECT * FROM (VALUES
        (1, 'crm-fixture', ':lead', 'lead_registered'),
        (2, 'wa-fixture', ':before-opt-in', 'message_received'),
        (3, 'local-control', ':opt-in', 'ai_enabled'),
        (4, 'wa-fixture', ':first', 'message_received'),
        (5, 'wa-fixture', ':first', 'message_received'),
        (6, 'local-control', ':human', 'human_handoff'),
        (7, 'wa-fixture', ':after', 'message_received')
    ) AS events(step, provider, event_suffix, event_type) ORDER BY step LOOP
        v_decisions := array_append(v_decisions, julia_demo.apply_event(
            e.provider, v_id || e.event_suffix, v_id, e.event_type
        ));
    END LOOP;

    SELECT owner INTO v_owner FROM julia_demo.conversations WHERE id = v_id;
    SELECT count(*) INTO v_inbox FROM julia_demo.inbox WHERE conversation_id = v_id;
    SELECT count(*) INTO v_outbox FROM julia_demo.outbox WHERE conversation_id = v_id;
    IF v_owner IS DISTINCT FROM 'human' OR v_inbox <> 6 OR v_outbox <> 1 OR
       v_decisions IS DISTINCT FROM ARRAY['registered', 'blocked_unassigned', 'ai_enabled',
            'queued_for_ai', 'duplicate', 'human_handoff', 'blocked_human']::text[] THEN
        RAISE EXCEPTION 'Handoff demo failed its assertions';
    END IF;

    RETURN jsonb_build_object('conversation_id', v_id, 'owner', v_owner,
        'inbox_events', v_inbox, 'queued_replies', v_outbox, 'decisions', v_decisions);
END;
$$;

COMMIT;
