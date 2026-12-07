-- Post-cleanup application DDL. No data or production grants. Functions run as invoker.

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

CREATE SCHEMA julia;

CREATE EXTENSION IF NOT EXISTS vector WITH SCHEMA public;

COMMENT ON EXTENSION vector IS 'vector data type and ivfflat and hnsw access methods';

CREATE FUNCTION julia.attention_allowed(p jsonb) RETURNS boolean
    LANGUAGE sql STABLE SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
 SELECT EXISTS(SELECT 1 FROM public.sdr_conversations c WHERE c.id=(p->>'conversation_id')::bigint AND c.c2s_lead_id=p->>'c2s_lead_id' AND (julia.voluntary_inbound(p) OR (julia.seller_allowed(c.seller_id,'automatic') AND c.proactive_suspended_at IS NULL)));
$$;

CREATE FUNCTION julia.authorize_tool(p jsonb, p_owner text, p_module text, p_version integer, p_capability text) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
DECLARE cap jsonb; active boolean;
BEGIN
 SELECT EXISTS(SELECT 1 FROM julia.conversation_state s JOIN julia.turns t ON t.conversation_key=s.conversation_key
 JOIN public.sdr_conversations c ON c.id=s.conversation_id
 WHERE s.conversation_key=p->>'sessionId' AND t.event_key=p->>'event_key' AND t.owner=p_owner
 AND s.lease_owner=p_owner AND s.lease_until>clock_timestamp() AND t.status='processing'
 AND c.status='AI_ACTIVE' AND c.c2s_lead_id=p->>'c2s_lead_id' AND julia.attention_allowed(p)) INTO active;
 SELECT to_jsonb(c)||jsonb_build_object('module_id',m.id,'module_version',m.version) INTO cap
 FROM julia.published_modules m JOIN julia.module_capabilities mc ON mc.module_id=m.id AND mc.module_version=m.version
 JOIN julia.capabilities c ON c.id=mc.capability_id
 WHERE m.id=p_module AND m.version=p_version AND c.id=p_capability AND c.enabled AND active;
 INSERT INTO julia.tool_logs(conversation_key,event_key,module_id,module_version,capability_id,authorized,result_code)
 VALUES(p->>'sessionId',p->>'event_key',p_module,p_version,p_capability,cap IS NOT NULL,CASE WHEN cap IS NULL THEN 'denied' ELSE 'authorized_pending_validation' END);
 RETURN cap;
END $$;

CREATE FUNCTION julia.capture_contact_signal() RETURNS trigger
    LANGUAGE plpgsql SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $_$
DECLARE combined text; previous_question text; short_reply text; stamp timestamptz:=coalesce(nullif(NEW.payload->>'received_at','')::timestamptz,clock_timestamp());
BEGIN
 IF NEW.kind='inbound' AND NOT EXISTS(SELECT 1 FROM public.sdr_events e WHERE e.event_key=NEW.event_key) THEN
  -- Recent fragments from the same lead only. Never mix outgoing text, old refusals or another CRM lead.
  PERFORM 1 FROM public.sdr_conversations WHERE id=NEW.conversation_id FOR UPDATE;
  SELECT string_agg(x.body,E'\n' ORDER BY x.at,x.id) INTO combined FROM(
   SELECT e.id,e.payload->>'chatInput' AS body,coalesce(nullif(e.payload->>'received_at','')::timestamptz, nullif(e.payload->>'sdr_batch_arrived_at','')::timestamptz) AS at
   FROM public.sdr_events e WHERE e.conversation_id=NEW.conversation_id AND e.kind='inbound'
    AND e.payload->>'c2s_lead_id'=NEW.payload->>'c2s_lead_id'
    AND coalesce(nullif(e.payload->>'received_at','')::timestamptz,nullif(e.payload->>'sdr_batch_arrived_at','')::timestamptz) BETWEEN stamp-interval '90 seconds' AND stamp
   UNION ALL SELECT 9223372036854775807::bigint,NEW.payload->>'chatInput',stamp
  ) x;
  -- A short answer is a pause/refusal only after an actual matching question.
  -- This never interprets 'não' after a property-preference question as an opt-out.
  SELECT lower(translate(body,'áàâãäéèêëíìîïóòôõöúùûüç','aaaaaeeeeiiiiooooouuuuc')) INTO previous_question
  FROM public.sdr_messages WHERE conversation_id=NEW.conversation_id AND direction='outbound'
    AND occurred_at<=stamp AND occurred_at>stamp-interval '48 hours' ORDER BY occurred_at DESC,id DESC LIMIT 1;
  short_reply:=trim(regexp_replace(lower(translate(coalesce(NEW.payload->>'chatInput',''),'áàâãäéèêëíìîïóòôõöúùûüç','aaaaaeeeeiiiiooooouuuuc')),'\s+',' ','g'));
  IF previous_question ~ '(busca|avaliando imoveis).*(mais adiante|outro momento|depois|pausar)' THEN
    IF short_reply ~ '^(prefiro |melhor |deixa (pra |para )?)?(mais adiante|mais pra frente|mais para frente|depois|outro momento)([.!?, ]+(obrigad[oa]))?[.!?, ]*$' THEN
      PERFORM julia.record_contact_signal(NEW.conversation_id,NEW.payload->>'c2s_lead_id','Fale comigo depois',NEW.event_key,stamp); RETURN NEW;
    ELSIF short_reply ~ '^(nao|nao mais)([.!?, ]+(obrigad[oa]))?[.!?, ]*$' THEN
      PERFORM julia.record_contact_signal(NEW.conversation_id,NEW.payload->>'c2s_lead_id','Não tenho interesse',NEW.event_key,stamp); RETURN NEW;
    END IF;
  END IF;
  -- An explicit current signal wins; fragments only supplement an otherwise incomplete message.
  PERFORM julia.record_contact_signal(NEW.conversation_id,NEW.payload->>'c2s_lead_id',
   CASE WHEN julia.contact_signal(NEW.payload->>'chatInput') IS NOT NULL THEN NEW.payload->>'chatInput' ELSE combined END,NEW.event_key,stamp);
 END IF;
 RETURN NEW;
END $_$;

CREATE FUNCTION julia.claim_followup_tag() RETURNS jsonb
    LANGUAGE plpgsql SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
DECLARE p julia.followup_preferences%ROWTYPE;
BEGIN
 SELECT f.* INTO p FROM julia.followup_preferences f JOIN public.sdr_conversations c ON c.id=f.conversation_id AND c.c2s_lead_id=f.c2s_lead_id
 WHERE greatest(f.tag_synced_revision,f.tag_skipped_revision)<f.revision AND (f.tag_claimed_until IS NULL OR f.tag_claimed_until<now()) AND julia.seller_allowed(c.seller_id,'automatic') AND c.proactive_suspended_at IS NULL
 ORDER BY f.updated_at FOR UPDATE OF f SKIP LOCKED LIMIT 1;
 IF p.conversation_id IS NULL THEN RETURN NULL; END IF;
 UPDATE julia.followup_preferences SET tag_claimed_until=now()+interval '3 minutes' WHERE conversation_id=p.conversation_id AND c2s_lead_id=p.c2s_lead_id;
 RETURN to_jsonb(p)||jsonb_build_object('catalog',(SELECT jsonb_agg(to_jsonb(t)) FROM julia.followup_tags t));
END $$;

CREATE FUNCTION julia.claim_turn(p jsonb, p_owner text) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
DECLARE c public.sdr_conversations; s julia.conversation_state; t julia.turns; ord bigint; k text:=p->>'sessionId';
BEGIN
 IF k IS NULL OR length(k)>256 OR NULLIF(p->>'event_key','') IS NULL OR NULLIF(p_owner,'') IS NULL THEN
  RAISE EXCEPTION 'Invalid turn identity'; END IF;
 SELECT * INTO c FROM public.sdr_conversations WHERE id=(p->>'conversation_id')::bigint;
 IF NOT FOUND OR c.status<>'AI_ACTIVE' OR c.c2s_lead_id IS DISTINCT FROM p->>'c2s_lead_id'
 OR k IS DISTINCT FROM c.session_name||':'||c.phone||':'||c.c2s_lead_id
 OR NOT julia.attention_allowed(p) THEN RETURN jsonb_build_object('status','ineligible'); END IF;
 SELECT id INTO ord FROM public.sdr_events WHERE conversation_id=c.id AND event_key=p->>'event_key';
 IF ord IS NULL THEN RAISE EXCEPTION 'Turn event is not persisted'; END IF;
 INSERT INTO julia.conversation_state(conversation_key,conversation_id) VALUES(k,c.id) ON CONFLICT DO NOTHING;
 SELECT * INTO s FROM julia.conversation_state WHERE conversation_key=k FOR UPDATE;
 SELECT * INTO t FROM julia.turns WHERE conversation_key=k AND event_key=p->>'event_key';
 IF FOUND AND t.status IN ('prepared','sent') THEN
  RETURN jsonb_build_object('status','cached','response',t.response); END IF;
 IF t.attempts>=3 AND t.status IN ('failed','processing') THEN RETURN jsonb_build_object('status','exhausted'); END IF;
 IF ord<s.last_event_order THEN RETURN jsonb_build_object('status','superseded'); END IF;
 IF s.lease_until>clock_timestamp() THEN RETURN jsonb_build_object('status','busy'); END IF;
 UPDATE julia.conversation_state SET lease_owner=p_owner,lease_until=clock_timestamp()+interval '5 minutes',updated_at=now() WHERE conversation_key=k;
 INSERT INTO julia.turns(conversation_key,event_key,event_order,owner,status,request,attempts) VALUES(k,p->>'event_key',ord,p_owner,'processing',p,1)
 ON CONFLICT(conversation_key,event_key) DO UPDATE SET owner=excluded.owner,status='processing',request=excluded.request,attempts=julia.turns.attempts+1,error_code=NULL,updated_at=now();
 RETURN jsonb_build_object('status','claimed','state',to_jsonb(s),'revision',s.revision,'event_order',ord);
END $$;

CREATE FUNCTION julia.confirm_followup_tag(p_id bigint, p_lead text, p_revision bigint) RETURNS boolean
    LANGUAGE plpgsql SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia'
    AS $$
BEGIN
 UPDATE julia.followup_preferences SET tag_synced_revision=p_revision,tag_claimed_until=NULL,tag_last_error=NULL WHERE conversation_id=p_id AND c2s_lead_id=p_lead AND revision=p_revision;
 RETURN FOUND;
END $$;

CREATE FUNCTION julia.confirm_memory(p jsonb) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
DECLARE t julia.turns; o public.sdr_outbox; added integer; conversation bigint; client_text text;
BEGIN
 SELECT * INTO t FROM julia.turns WHERE conversation_key=p->>'sessionId' AND event_key=p->>'event_key' FOR UPDATE;
 IF NOT FOUND OR t.status NOT IN ('prepared','sent') THEN RETURN false; END IF;
 SELECT conversation_id INTO conversation FROM julia.conversation_state WHERE conversation_key=t.conversation_key;
 SELECT * INTO o FROM public.sdr_outbox WHERE event_key=p->>'outbox_key'
 AND conversation_id=conversation AND status='sent' AND external_id=p->>'waha_message_id'
 AND send_context->>'sessionId'=t.conversation_key AND send_context->>'event_key'=t.event_key;
 IF NOT FOUND THEN RETURN false; END IF;
 client_text:=COALESCE(t.request->>'chatInput',p->>'chatInput');
 IF client_text IS NULL OR length(trim(o.body))=0 THEN RETURN false; END IF;
 INSERT INTO julia.memory_receipts(conversation_key,event_key) VALUES(t.conversation_key,t.event_key) ON CONFLICT DO NOTHING;
 GET DIAGNOSTICS added=ROW_COUNT;
 IF added=0 THEN RETURN false; END IF;
 INSERT INTO public.n8n_chat_histories(session_id,message) VALUES
 (t.conversation_key||':conversation',jsonb_build_object('type','human','data',jsonb_build_object('content',client_text,'additional_kwargs','{}'::jsonb,'response_metadata','{}'::jsonb))),
 (t.conversation_key||':conversation',jsonb_build_object('type','ai','data',jsonb_build_object('content',o.body,'additional_kwargs','{}'::jsonb,'response_metadata','{}'::jsonb)));
 UPDATE julia.turns SET status='sent',updated_at=now() WHERE conversation_key=t.conversation_key AND event_key=t.event_key;
 RETURN true;
END $$;

CREATE FUNCTION julia.contact_signal(p_text text) RETURNS text
    LANGUAGE plpgsql IMMUTABLE
    SET search_path TO 'pg_catalog'
    AS $_$
DECLARE t text:=trim(regexp_replace(lower(translate(coalesce(p_text,''),'áàâãäéèêëíìîïóòôõöúùûüç','aaaaaeeeeiiiiooooouuuuc')),'\s+',' ','g'));
BEGIN
 t:=regexp_replace(t,'\m(n|naum)\M','nao','g');
 t:=regexp_replace(t,'\m(qro|qero)\M','quero','g');
 t:=regexp_replace(t,'\m(interece|interese|intereçe|interresse)\M','interesse','g');
 -- Explicit cessation has priority over resumption or product preferences.
 IF t ~ '(numero|contato|telefone) (esta )?(errado|incorreto)|nao (fui|foi) eu que (pedi|solicitei|fiz)|nao (pedi|solicitei|autorizei) (nada|esse contato|este contato|contato|atendimento|informacoes)|nao quero (esse|este) contato|nao (me )?(mande|envie|ligue|contate)|nao quero receber|nao entre em contato|pare de (me )?(mandar|enviar|ligar|incomodar)|remov[ae].*(numero|contato)|exclu[ai].*(numero|contato)' THEN RETURN 'nao_contatar'; END IF;
 IF t ~ 'nao quero (falar|conversar|conversa) com (a |uma |um |o )?(ia|inteligencia artificial|robo)|nao (gosto|aceito) (de )?(falar|conversar|conversa) com (a |uma |um |o )?(ia|robo)|prefiro (falar|conversar) com (uma )?pessoa' THEN RETURN 'recusou_ia'; END IF;
 IF t ~ '(^|[^a-z])ja (consegui|cinsegui|comprei|aluguei|resolvi)([^a-z]|$)|ja (achei|encontrei).*(imovel|apartamento|casa)' THEN RETURN 'ja_conseguiu'; END IF;
 IF t ~ '(nao tenho interesse|sem interesse|nao estou interessad[oa])([.!?, ]*$|[.!?, ]+(obrigad[oa]|obg|brigad[oa]|valeu)| em (imoveis|comprar|alugar)([.!?, ]|$))|nao quero (mais|continuar|seguir)([.!?, ]*$|[.!?, ]+(obrigad[oa]|atendimento|receber|conversar))|pode encerrar|nao (estou|estamos|to) (mais )?(procurando|buscando) (imoveis|um imovel|imovel|apartamento|casa)([.!?, ]*$|[.!?, ]+(agora|no momento|obrigad[oa]))|nao preciso (de )?(atendimento|imovel|imoveis)|nao precisa (mais|nao)([.!?, ]|$)|(^|[.!?,] )nao precisa[.!?, ]*$' THEN RETURN 'sem_interesse'; END IF;
 IF t ~ 'prefiro (deixar|retomar|conversar).*(mais adiante|mais pra frente|mais para frente|outro momento|depois)|deixar (a |essa |minha )?busca (para )?(mais adiante|depois|outro momento)|(prefiro|quero|pode|vamos).*(adiar (a |minha )?busca|pausar (o |este )?atendimento)|nao estou procurando (mais|agora)|nao vou (comprar|alugar) agora|fale comigo (mais pra frente|depois|outro dia)' THEN RETURN 'adiou_busca'; END IF;
 IF t ~ '(quero|podemos|gostaria de) (retomar|continuar|voltar) (a |com a |o |com o )?(busca|procurar|atendimento|conversa)|voltei (a |para )?(procurar|buscar)|tenho interesse (novamente|sim)|agora (quero|posso) (comprar|alugar|conversar)|pode voltar a (me )?(mandar|enviar)' THEN RETURN 'retomado'; END IF;
 RETURN NULL;
END $_$;

CREATE FUNCTION julia.fail_turn(p_key text, p_event text, p_owner text, p_code text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'julia'
    AS $$
BEGIN
 UPDATE julia.conversation_state SET lease_owner=NULL,lease_until=NULL,updated_at=now() WHERE conversation_key=p_key AND lease_owner=p_owner;
 IF NOT FOUND THEN RETURN false; END IF;
 UPDATE julia.turns SET status='failed',error_code=left(p_code,64),updated_at=now() WHERE conversation_key=p_key AND event_key=p_event AND owner=p_owner AND status='processing';
 RETURN true;
END $$;

CREATE FUNCTION julia.finish_turn(p jsonb, p_owner text, p_revision bigint, p_module text, p_version integer, p_response jsonb, p_patch jsonb, p_decision jsonb) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
DECLARE s julia.conversation_state; t julia.turns; c public.sdr_conversations; reason text;
BEGIN
 SELECT * INTO s FROM julia.conversation_state WHERE conversation_key=p->>'sessionId' FOR UPDATE;
 IF NOT FOUND OR s.lease_owner IS DISTINCT FROM p_owner OR s.lease_until<=clock_timestamp() OR s.revision<>p_revision THEN
  RAISE EXCEPTION 'Lease or revision lost'; END IF;
 SELECT * INTO t FROM julia.turns WHERE conversation_key=s.conversation_key AND event_key=p->>'event_key' FOR UPDATE;
 IF NOT FOUND OR t.owner IS DISTINCT FROM p_owner OR t.status<>'processing' THEN RAISE EXCEPTION 'Turn ownership lost'; END IF;
 SELECT * INTO c FROM public.sdr_conversations WHERE id=s.conversation_id;
 IF c.status<>'AI_ACTIVE' OR c.c2s_lead_id IS DISTINCT FROM p->>'c2s_lead_id' OR NOT julia.attention_allowed(p)
 OR EXISTS(SELECT 1 FROM public.sdr_events e WHERE e.conversation_id=c.id AND e.kind='inbound' AND e.id>t.event_order) THEN
  UPDATE julia.turns SET status='superseded',updated_at=now() WHERE conversation_key=s.conversation_key AND event_key=t.event_key;
  UPDATE julia.conversation_state SET lease_owner=NULL,lease_until=NULL WHERE conversation_key=s.conversation_key;
  RETURN jsonb_build_object('status','superseded');
 END IF;
 IF NOT EXISTS(SELECT 1 FROM julia.published_modules WHERE id=p_module AND version=p_version) THEN RAISE EXCEPTION 'Module publication changed'; END IF;
 IF jsonb_typeof(p_patch)<>'object' OR length(trim(p_response->>'output'))=0 THEN RAISE EXCEPTION 'Invalid prepared response'; END IF;
 UPDATE julia.conversation_state SET active_module_id=p_module,active_module_version=p_version,context=context||p_patch,
  revision=revision+1,last_event_order=t.event_order,lease_owner=NULL,lease_until=NULL,updated_at=now() WHERE conversation_key=s.conversation_key;
 UPDATE julia.turns SET status='prepared',module_id=p_module,module_version=p_version,response=p_response,updated_at=now()
  WHERE conversation_key=s.conversation_key AND event_key=t.event_key;
 INSERT INTO julia.routing_logs(conversation_key,event_key,previous_module_id,selected_module_id,selected_version,decision_action,reason_code)
 VALUES(s.conversation_key,t.event_key,s.active_module_id,p_module,p_version,p_decision->>'action',p_decision->>'reason_code');
 RETURN jsonb_build_object('status','prepared','response',p_response);
END $$;

CREATE FUNCTION julia.followup_allowed(p_id bigint, p_lead text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
 SELECT NOT EXISTS(SELECT 1 FROM julia.followup_preferences WHERE conversation_id=p_id AND c2s_lead_id=p_lead AND state<>'active') AND NOT EXISTS(SELECT 1 FROM public.sdr_conversations WHERE id=p_id AND c2s_lead_id=p_lead AND proactive_suspended_at IS NOT NULL);
$$;

CREATE FUNCTION julia.followup_snapshot(p_id bigint, p_lead text) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia'
    AS $$
 SELECT coalesce((SELECT jsonb_build_object('state',state,'reason',reason,'event_key',signal_event_key,'signal_at',signal_at,'revision',revision) FROM julia.followup_preferences WHERE conversation_id=p_id AND c2s_lead_id=p_lead),'{}'::jsonb)
$$;

CREATE FUNCTION julia.guard_proactive_owner() RETURNS trigger
    LANGUAGE plpgsql SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
BEGIN
 IF TG_OP='UPDATE' AND OLD.c2s_lead_id IS NOT DISTINCT FROM NEW.c2s_lead_id THEN NEW.proactive_suspended_at:=OLD.proactive_suspended_at;NEW.proactive_suspend_reason:=OLD.proactive_suspend_reason; ELSIF TG_OP='UPDATE' THEN NEW.proactive_suspended_at:=NULL;NEW.proactive_suspend_reason:=NULL; END IF;
 IF NOT julia.seller_allowed(NEW.seller_id,'automatic') THEN NEW.proactive_suspended_at:=coalesce(NEW.proactive_suspended_at,now());NEW.proactive_suspend_reason:='responsavel_fora_da_lista'; END IF;
 IF NEW.proactive_suspended_at IS NOT NULL THEN
 UPDATE public.sdr_outbox SET status='cancelled',last_error='responsavel_fora_da_lista' WHERE conversation_id=NEW.id AND status='pending' AND attempts=0 AND kind<>'inbound' AND NOT EXISTS(SELECT 1 FROM public.sdr_events e WHERE e.conversation_id=NEW.id AND e.event_key=sdr_outbox.send_context->>'event_key' AND e.kind='inbound') AND (send_context->>'c2s_lead_id' IS NULL OR send_context->>'c2s_lead_id'=NEW.c2s_lead_id);
 UPDATE julia.followup_preferences SET tag_skipped_revision=revision,tag_claimed_until=NULL,tag_last_error='responsavel_fora_da_lista' WHERE conversation_id=NEW.id AND c2s_lead_id=NEW.c2s_lead_id AND tag_synced_revision<revision;
 END IF;RETURN NEW;
END $$;

CREATE FUNCTION julia.guard_published_version() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'julia'
    AS $$
BEGIN
 IF TG_TABLE_NAME='module_versions' THEN
  IF OLD.status='published' THEN RAISE EXCEPTION 'Published module versions are immutable'; END IF;
 ELSE
  IF TG_OP<>'INSERT' AND EXISTS(SELECT 1 FROM julia.module_versions v WHERE v.module_id=OLD.module_id AND v.version=OLD.module_version AND v.status='published') THEN
   RAISE EXCEPTION 'Published capability assignments are immutable';
  END IF;
  IF TG_OP<>'DELETE' AND EXISTS(SELECT 1 FROM julia.module_versions v WHERE v.module_id=NEW.module_id AND v.version=NEW.module_version AND v.status='published') THEN
   RAISE EXCEPTION 'Published capability assignments are immutable';
  END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END $$;

CREATE FUNCTION julia.mark_followup_exhausted() RETURNS trigger
    LANGUAGE plpgsql SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
DECLARE c public.sdr_conversations%ROWTYPE;anchor timestamptz;n integer;
BEGIN
 IF NEW.kind<>'reactivation' OR NEW.status<>'sent' OR OLD.status='sent' THEN RETURN NEW; END IF;
 SELECT * INTO c FROM public.sdr_conversations WHERE id=NEW.conversation_id;
 IF c.status<>'AI_ACTIVE' OR c.c2s_lead_id IS DISTINCT FROM NEW.send_context->>'c2s_lead_id' THEN RETURN NEW; END IF;
 anchor:=coalesce(c.last_inbound_at,c.initial_sent_at,c.created_at);
 SELECT count(*) INTO n FROM public.sdr_outbox WHERE conversation_id=c.id AND kind='reactivation' AND status='sent' AND sent_at>=anchor;
 IF n<4 OR c.last_inbound_at>NEW.sent_at THEN RETURN NEW; END IF;
 INSERT INTO julia.followup_preferences(conversation_id,c2s_lead_id,state,reason,signal_event_key,signal_at)
 VALUES(c.id,c.c2s_lead_id,'stopped','sem_resposta',NEW.event_key,NEW.sent_at)
 ON CONFLICT(conversation_id,c2s_lead_id) DO UPDATE SET state='stopped',reason='sem_resposta',signal_event_key=excluded.signal_event_key,signal_at=excluded.signal_at,revision=followup_preferences.revision+1,tag_claimed_until=NULL,updated_at=now()
 WHERE followup_preferences.signal_at<=excluded.signal_at AND followup_preferences.state='active';
 RETURN NEW;
END $$;

CREATE FUNCTION julia.record_contact_signal(p_id bigint, p_lead text, p_text text, p_event text, p_at timestamp with time zone) RETURNS void
    LANGUAGE plpgsql SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
DECLARE sig text:=julia.contact_signal(p_text);prev julia.followup_preferences%ROWTYPE;mode text;
BEGIN
 -- Serialize first insert as well as updates for the same conversation.
 PERFORM 1 FROM public.sdr_conversations WHERE id=p_id FOR UPDATE;
 IF NOT EXISTS(SELECT 1 FROM public.sdr_conversations c WHERE c.id=p_id AND c.c2s_lead_id=p_lead) THEN RETURN; END IF;
 SELECT * INTO prev FROM julia.followup_preferences WHERE conversation_id=p_id AND c2s_lead_id=p_lead FOR UPDATE;
 IF prev.signal_event_key=p_event OR prev.signal_at>p_at THEN RETURN; END IF;
 IF prev.reason='nao_contatar' AND sig='retomado' THEN RETURN; END IF;
 IF sig IS NULL AND prev.reason='sem_resposta' AND prev.state<>'active' THEN sig:='retomado'; END IF;
 IF sig IS NULL OR (sig='retomado' AND (prev.state IS NULL OR prev.state='active')) THEN RETURN; END IF;
 -- Repeated refusals do not create repeated farewell messages or tag churn.
 IF prev.state IN('stopped','paused') AND sig<>'retomado' AND (sig=prev.reason OR prev.reason='nao_contatar') THEN RETURN; END IF;
 mode:=CASE WHEN sig='retomado' THEN 'active' WHEN sig='adiou_busca' THEN 'paused' ELSE 'stopped' END;
 INSERT INTO julia.followup_preferences(conversation_id,c2s_lead_id,state,reason,signal_event_key,signal_at)
 VALUES(p_id,p_lead,mode,sig,p_event,p_at)
 ON CONFLICT(conversation_id,c2s_lead_id) DO UPDATE SET state=excluded.state,reason=excluded.reason,signal_event_key=excluded.signal_event_key,signal_at=excluded.signal_at,revision=followup_preferences.revision+1,tag_claimed_until=NULL,tag_last_error=NULL,updated_at=now();
 -- Invalidate queued sends in the same transaction as the inbound decision.
 IF mode<>'active' THEN UPDATE public.sdr_outbox SET status='cancelled',last_error='Acompanhamento encerrado: '||sig WHERE conversation_id=p_id AND kind='reactivation' AND status='pending'; END IF;
END $$;

CREATE FUNCTION julia.record_delivery_check(p_outbox bigint, p_result text, p_evidence jsonb, p_note text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
DECLARE o public.sdr_outbox%ROWTYPE;c public.sdr_conversations%ROWTYPE;stamp timestamptz;mid text;confirmed boolean:=false;mem boolean:=false;
BEGIN
 SELECT * INTO o FROM public.sdr_outbox WHERE id=p_outbox FOR UPDATE;
 IF o.id IS NULL OR o.status NOT IN('failed','sending') OR o.attempts<1 THEN RETURN jsonb_build_object('status','not_eligible'); END IF;
 SELECT * INTO c FROM public.sdr_conversations WHERE id=o.conversation_id;
 IF NOT julia.seller_allowed(c.seller_id,'automatic') OR c.c2s_lead_id IS DISTINCT FROM o.send_context->>'c2s_lead_id' THEN RETURN jsonb_build_object('status','not_eligible'); END IF;
 IF p_result='confirmed' THEN
  mid:=p_evidence->>'id';stamp:=to_timestamp((p_evidence->>'timestamp')::double precision);
  confirmed:=coalesce((p_evidence->>'fromMe')::boolean,false) AND coalesce((p_evidence->>'ack')::integer,-1)>=1 AND length(coalesce(mid,''))>10
   AND p_evidence->>'body'=o.body AND abs(extract(epoch FROM(stamp-coalesce(o.send_claimed_at,o.created_at))))<=180
   AND p_evidence->>'checked_chat_id'=c.phone||'@c.us'
   AND NOT EXISTS(SELECT 1 FROM public.sdr_outbox x WHERE x.external_id=mid AND x.id<>o.id);
  IF NOT confirmed THEN RAISE EXCEPTION 'Delivery evidence did not match reserved message'; END IF;
  UPDATE public.sdr_outbox SET status='sent',sent_at=stamp,external_id=mid,last_error=NULL WHERE id=o.id;
  UPDATE public.sdr_conversations SET initial_sent_at=CASE WHEN o.kind IN('new_lead','inbound') THEN coalesce(initial_sent_at,stamp) ELSE initial_sent_at END,last_outbound_at=greatest(last_outbound_at,stamp),updated_at=now() WHERE id=c.id AND c2s_lead_id=o.send_context->>'c2s_lead_id';
  INSERT INTO public.sdr_messages(conversation_id,external_id,direction,body,occurred_at) VALUES(c.id,mid,'outbound',o.body,stamp) ON CONFLICT(external_id) DO NOTHING;
  INSERT INTO public.sdr_c2s_history_queue(external_id,c2s_lead_id,direction,payload) VALUES('wa:Julia:'||mid,c.c2s_lead_id,'outbound',jsonb_build_object('body','Júlia (IA): '||o.body,'from','bot','external_id','wa:Julia:'||mid,'created_at',stamp,'origin','whatsapp','message_type','text')) ON CONFLICT(external_id) DO NOTHING;
  -- A late provider confirmation must also finish the first-attendance label stage.
  -- Never reopen a stopped/human conversation while reconciling an older message.
  IF o.kind IN('new_lead','inbound') AND c.initial_sent_at IS NULL AND c.status='AI_ACTIVE' AND julia.followup_allowed(c.id,c.c2s_lead_id) THEN
   INSERT INTO julia.followup_preferences(conversation_id,c2s_lead_id,state,reason,signal_event_key,signal_at)
   VALUES(c.id,c.c2s_lead_id,'active','retomado','delivery-confirm:'||o.event_key,stamp)
   ON CONFLICT(conversation_id,c2s_lead_id) DO NOTHING;
  END IF;
  mem:=julia.confirm_memory(o.send_context||jsonb_build_object('outbox_key',o.event_key,'waha_message_id',mid,'output',o.body));
 END IF;
 INSERT INTO julia.delivery_checks(outbox_id,result,message_id,note) VALUES(o.id,p_result,CASE WHEN confirmed THEN mid END,left(p_note,500)) ON CONFLICT(outbox_id) DO UPDATE SET checked_at=now(),result=excluded.result,message_id=excluded.message_id,note=excluded.note;
 RETURN jsonb_build_object('outbox_id',o.id,'result',p_result,'confirmed',confirmed,'memory_confirmed',mem,'resent',false);
END $$;

CREATE FUNCTION julia.record_selection(p jsonb, p_owner text, p_module text, p_version integer, p_decision jsonb) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'julia'
    AS $$
DECLARE previous_id text;
BEGIN
 SELECT s.active_module_id INTO previous_id FROM julia.conversation_state s
 WHERE s.conversation_key=p->>'sessionId' AND s.lease_owner=p_owner AND s.lease_until>clock_timestamp();
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM julia.published_modules WHERE id=p_module AND version=p_version) THEN RETURN false; END IF;
 UPDATE julia.turns SET module_id=p_module,module_version=p_version,updated_at=now()
 WHERE conversation_key=p->>'sessionId' AND event_key=p->>'event_key' AND owner=p_owner AND status='processing';
 IF NOT FOUND THEN RETURN false; END IF;
 INSERT INTO julia.routing_logs(conversation_key,event_key,previous_module_id,selected_module_id,selected_version,decision_action,reason_code,phase,decision_reason)
 VALUES(p->>'sessionId',p->>'event_key',previous_id,p_module,p_version,p_decision->>'action',p_decision->>'reason_code','selection',left(p_decision->>'reason',500));
 RETURN true;
END $$;

CREATE FUNCTION julia.seller_allowed(p_id text, p_permission text DEFAULT 'automatic'::text) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO 'pg_catalog', 'julia'
    AS $$
 SELECT EXISTS(SELECT 1 FROM julia.allowed_sellers s WHERE s.seller_id=p_id AND s.enabled
 AND CASE p_permission WHEN 'automatic' THEN s.allow_automatic WHEN 'handoff' THEN s.allow_handoff ELSE false END)
$$;

CREATE FUNCTION julia.voluntary_inbound(p jsonb) RETURNS boolean
    LANGUAGE sql STABLE SECURITY INVOKER
    SET search_path TO 'pg_catalog', 'julia', 'public'
    AS $$
 SELECT p->>'kind'='inbound' AND EXISTS(SELECT 1 FROM public.sdr_events e JOIN public.sdr_conversations c ON c.id=e.conversation_id WHERE c.id=(p->>'conversation_id')::bigint AND c.c2s_lead_id=p->>'c2s_lead_id' AND c.session_name||':'||c.phone||':'||c.c2s_lead_id=p->>'sessionId' AND e.event_key=p->>'event_key' AND e.kind='inbound' AND e.created_at>now()-interval '15 minutes');
$$;

SET default_tablespace = '';

SET default_table_access_method = heap;

CREATE TABLE julia.allowed_sellers (
    seller_id text NOT NULL,
    seller_name text NOT NULL,
    enabled boolean DEFAULT true NOT NULL,
    allow_automatic boolean DEFAULT true NOT NULL,
    allow_handoff boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT allowed_sellers_seller_id_check CHECK ((seller_id ~ '^[a-f0-9]{32}$'::text))
);

CREATE TABLE julia.capabilities (
    id text NOT NULL,
    name text NOT NULL,
    description text NOT NULL,
    kind text NOT NULL,
    implementation_id text NOT NULL,
    parameters_schema jsonb NOT NULL,
    enabled boolean DEFAULT false NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT capabilities_id_check CHECK ((id ~ '^[a-z][a-z0-9_]{0,63}$'::text)),
    CONSTRAINT capabilities_implementation_id_check CHECK ((implementation_id ~ '^[a-z][a-z0-9_]{0,63}$'::text)),
    CONSTRAINT capabilities_kind_check CHECK ((kind = ANY (ARRAY['retrieval'::text, 'workflow'::text, 'calculation'::text]))),
    CONSTRAINT capabilities_parameters_schema_check CHECK ((jsonb_typeof(parameters_schema) = 'object'::text))
);

CREATE TABLE julia.conversation_state (
    conversation_key text NOT NULL,
    conversation_id bigint NOT NULL,
    active_module_id text,
    active_module_version integer,
    context jsonb DEFAULT '{}'::jsonb NOT NULL,
    revision bigint DEFAULT 0 NOT NULL,
    last_event_order bigint DEFAULT 0 NOT NULL,
    lease_owner text,
    lease_until timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT conversation_state_check CHECK (((lease_owner IS NULL) = (lease_until IS NULL))),
    CONSTRAINT conversation_state_context_check CHECK ((jsonb_typeof(context) = 'object'::text))
);

CREATE TABLE julia.delivery_checks (
    outbox_id bigint NOT NULL,
    checked_at timestamp with time zone DEFAULT now() NOT NULL,
    result text NOT NULL,
    message_id text,
    note text,
    CONSTRAINT delivery_checks_result_check CHECK ((result = ANY (ARRAY['confirmed'::text, 'not_confirmed'::text, 'provider_error'::text, 'ambiguous'::text])))
);

CREATE TABLE julia.followup_preferences (
    conversation_id bigint NOT NULL,
    c2s_lead_id text NOT NULL,
    state text NOT NULL,
    reason text NOT NULL,
    signal_event_key text NOT NULL,
    signal_at timestamp with time zone NOT NULL,
    revision bigint DEFAULT 1 NOT NULL,
    tag_synced_revision bigint DEFAULT 0 NOT NULL,
    tag_claimed_until timestamp with time zone,
    tag_last_error text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    tag_skipped_revision bigint DEFAULT 0 NOT NULL,
    CONSTRAINT followup_preferences_state_check CHECK ((state = ANY (ARRAY['active'::text, 'paused'::text, 'stopped'::text])))
);

CREATE TABLE julia.followup_tags (
    reason text NOT NULL,
    tag_name text NOT NULL,
    tag_id text NOT NULL,
    CONSTRAINT followup_tags_tag_id_check CHECK ((tag_id ~ '^[a-f0-9]{32}$'::text))
);

CREATE TABLE julia.memory_receipts (
    conversation_key text NOT NULL,
    event_key text NOT NULL,
    confirmed_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE julia.module_capabilities (
    module_id text NOT NULL,
    module_version integer NOT NULL,
    capability_id text NOT NULL
);

CREATE TABLE julia.module_versions (
    module_id text NOT NULL,
    version integer NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    description text NOT NULL,
    instructions text NOT NULL,
    restrictions jsonb DEFAULT '[]'::jsonb NOT NULL,
    output_schema jsonb NOT NULL,
    knowledge_base_id text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    published_at timestamp with time zone,
    CONSTRAINT module_versions_check CHECK (((status = 'published'::text) = (published_at IS NOT NULL))),
    CONSTRAINT module_versions_description_check CHECK ((length(TRIM(BOTH FROM description)) > 0)),
    CONSTRAINT module_versions_instructions_check CHECK ((length(TRIM(BOTH FROM instructions)) > 0)),
    CONSTRAINT module_versions_output_schema_check CHECK ((jsonb_typeof(output_schema) = 'object'::text)),
    CONSTRAINT module_versions_restrictions_check CHECK ((jsonb_typeof(restrictions) = 'array'::text)),
    CONSTRAINT module_versions_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text]))),
    CONSTRAINT module_versions_version_check CHECK ((version > 0))
);

CREATE TABLE julia.modules (
    id text NOT NULL,
    name text NOT NULL,
    enabled boolean DEFAULT false NOT NULL,
    published_version integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT modules_id_check CHECK ((id ~ '^[a-z][a-z0-9_]{0,63}$'::text))
);

CREATE TABLE julia.turns (
    conversation_key text NOT NULL,
    event_key text NOT NULL,
    event_order bigint NOT NULL,
    owner text NOT NULL,
    status text NOT NULL,
    module_id text,
    module_version integer,
    response jsonb,
    error_code text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    request jsonb,
    attempts integer DEFAULT 0 NOT NULL,
    CONSTRAINT turns_status_check CHECK ((status = ANY (ARRAY['processing'::text, 'prepared'::text, 'sent'::text, 'failed'::text, 'superseded'::text])))
);

CREATE TABLE public.sdr_outbox (
    id bigint NOT NULL,
    conversation_id bigint NOT NULL,
    event_key text NOT NULL,
    kind text NOT NULL,
    body text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    external_id text,
    attempts integer DEFAULT 0 NOT NULL,
    last_error text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    sent_at timestamp with time zone,
    send_context jsonb,
    send_claimed_at timestamp with time zone,
    CONSTRAINT sdr_outbox_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'sending'::text, 'sent'::text, 'failed'::text, 'cancelled'::text])))
);

CREATE VIEW julia.pending_memory_confirmations AS
 SELECT t.conversation_key,
    t.event_key,
    o.sent_at,
    (COALESCE(o.send_context, '{}'::jsonb) || jsonb_build_object('sessionId', t.conversation_key, 'event_key', t.event_key, 'outbox_key', o.event_key, 'chatInput', (t.request ->> 'chatInput'::text), 'output', o.body, 'waha_message_id', o.external_id)) AS input
   FROM ((julia.turns t
     JOIN julia.conversation_state s USING (conversation_key))
     JOIN public.sdr_outbox o ON (((o.conversation_id = s.conversation_id) AND ((o.send_context ->> 'sessionId'::text) = t.conversation_key) AND ((o.send_context ->> 'event_key'::text) = t.event_key))))
  WHERE ((t.status = 'prepared'::text) AND (o.status = 'sent'::text) AND (o.external_id IS NOT NULL) AND (NOT (EXISTS ( SELECT 1
           FROM julia.memory_receipts r
          WHERE ((r.conversation_key = t.conversation_key) AND (r.event_key = t.event_key))))));

CREATE VIEW julia.published_modules AS
 SELECT m.id,
    m.name,
    m.enabled,
    v.version,
    v.description,
    v.instructions,
    v.restrictions,
    v.output_schema,
    v.knowledge_base_id
   FROM (julia.modules m
     JOIN julia.module_versions v ON (((v.module_id = m.id) AND (v.version = m.published_version))))
  WHERE (m.enabled AND (v.status = 'published'::text));

CREATE TABLE julia.routing_logs (
    id bigint NOT NULL,
    conversation_key text NOT NULL,
    event_key text NOT NULL,
    previous_module_id text,
    selected_module_id text,
    selected_version integer,
    decision_action text,
    reason_code text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    phase text DEFAULT 'completed'::text NOT NULL,
    decision_reason text,
    CONSTRAINT routing_logs_decision_action_check CHECK ((decision_action = ANY (ARRAY['keep'::text, 'switch'::text, 'fallback'::text])))
);

CREATE SEQUENCE julia.routing_logs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE julia.routing_logs_id_seq OWNED BY julia.routing_logs.id;

CREATE TABLE julia.schema_migrations (
    version text NOT NULL,
    applied_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE julia.settings (
    id boolean DEFAULT true NOT NULL,
    default_module_id text NOT NULL,
    default_inbound_seller_id text,
    notification_seller_id text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT settings_id_check CHECK (id)
);

CREATE TABLE julia.tool_logs (
    id bigint NOT NULL,
    conversation_key text NOT NULL,
    event_key text NOT NULL,
    module_id text NOT NULL,
    module_version integer NOT NULL,
    capability_id text NOT NULL,
    authorized boolean NOT NULL,
    result_code text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE SEQUENCE julia.tool_logs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE julia.tool_logs_id_seq OWNED BY julia.tool_logs.id;

CREATE TABLE public.n8n_chat_histories (
    id integer NOT NULL,
    session_id character varying(255) NOT NULL,
    message jsonb NOT NULL
);

CREATE SEQUENCE public.n8n_chat_histories_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE public.n8n_chat_histories_id_seq OWNED BY public.n8n_chat_histories.id;

CREATE TABLE public.n8n_vectors_empreendimentos (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    text text,
    metadata jsonb,
    embedding public.vector
);

CREATE TABLE public.sdr_c2s_history_queue (
    external_id text NOT NULL,
    c2s_lead_id text NOT NULL,
    direction text NOT NULL,
    payload jsonb NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    next_attempt_at timestamp with time zone DEFAULT now() NOT NULL,
    attempt_started_at timestamp with time zone,
    last_http_status integer,
    last_error text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    synced_at timestamp with time zone,
    CONSTRAINT sdr_c2s_history_queue_attempts_check CHECK ((attempts >= 0)),
    CONSTRAINT sdr_c2s_history_queue_c2s_lead_id_check CHECK ((c2s_lead_id ~ '^[A-Fa-f0-9]{32}$'::text)),
    CONSTRAINT sdr_c2s_history_queue_direction_check CHECK ((direction = ANY (ARRAY['inbound'::text, 'outbound'::text]))),
    CONSTRAINT sdr_c2s_history_queue_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'sending'::text, 'synced'::text, 'retryable'::text, 'review'::text])))
);

CREATE TABLE public.sdr_conversations (
    id bigint NOT NULL,
    session_name text DEFAULT 'Julia'::text NOT NULL,
    phone text NOT NULL,
    c2s_lead_id text,
    customer_name text,
    product_name text,
    seller_id text,
    seller_name text,
    status text DEFAULT 'AI_ACTIVE'::text NOT NULL,
    initial_sent_at timestamp with time zone,
    last_inbound_at timestamp with time zone,
    last_outbound_at timestamp with time zone,
    last_c2s_update_at timestamp with time zone,
    reactivation_sent_at timestamp with time zone,
    human_notice_sent_at timestamp with time zone,
    lock_until timestamp with time zone,
    context jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    proactive_suspended_at timestamp with time zone,
    proactive_suspend_reason text,
    CONSTRAINT sdr_conversations_status_check CHECK ((status = ANY (ARRAY['AI_ACTIVE'::text, 'HUMAN_ACTIVE'::text, 'PAUSED'::text, 'CLOSED'::text])))
);

CREATE SEQUENCE public.sdr_conversations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE public.sdr_conversations_id_seq OWNED BY public.sdr_conversations.id;

CREATE TABLE public.sdr_events (
    id bigint NOT NULL,
    event_key text NOT NULL,
    conversation_id bigint,
    kind text NOT NULL,
    payload jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE SEQUENCE public.sdr_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE public.sdr_events_id_seq OWNED BY public.sdr_events.id;

CREATE TABLE public.sdr_messages (
    id bigint NOT NULL,
    conversation_id bigint NOT NULL,
    external_id text NOT NULL,
    direction text NOT NULL,
    body text NOT NULL,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT sdr_messages_direction_check CHECK ((direction = ANY (ARRAY['inbound'::text, 'outbound'::text])))
);

CREATE SEQUENCE public.sdr_messages_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE public.sdr_messages_id_seq OWNED BY public.sdr_messages.id;

CREATE SEQUENCE public.sdr_outbox_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE public.sdr_outbox_id_seq OWNED BY public.sdr_outbox.id;

ALTER TABLE ONLY julia.routing_logs ALTER COLUMN id SET DEFAULT nextval('julia.routing_logs_id_seq'::regclass);

ALTER TABLE ONLY julia.tool_logs ALTER COLUMN id SET DEFAULT nextval('julia.tool_logs_id_seq'::regclass);

ALTER TABLE ONLY public.n8n_chat_histories ALTER COLUMN id SET DEFAULT nextval('public.n8n_chat_histories_id_seq'::regclass);

ALTER TABLE ONLY public.sdr_conversations ALTER COLUMN id SET DEFAULT nextval('public.sdr_conversations_id_seq'::regclass);

ALTER TABLE ONLY public.sdr_events ALTER COLUMN id SET DEFAULT nextval('public.sdr_events_id_seq'::regclass);

ALTER TABLE ONLY public.sdr_messages ALTER COLUMN id SET DEFAULT nextval('public.sdr_messages_id_seq'::regclass);

ALTER TABLE ONLY public.sdr_outbox ALTER COLUMN id SET DEFAULT nextval('public.sdr_outbox_id_seq'::regclass);

ALTER TABLE ONLY julia.allowed_sellers
    ADD CONSTRAINT allowed_sellers_pkey PRIMARY KEY (seller_id);

ALTER TABLE ONLY julia.capabilities
    ADD CONSTRAINT capabilities_pkey PRIMARY KEY (id);

ALTER TABLE ONLY julia.conversation_state
    ADD CONSTRAINT conversation_state_pkey PRIMARY KEY (conversation_key);

ALTER TABLE ONLY julia.delivery_checks
    ADD CONSTRAINT delivery_checks_pkey PRIMARY KEY (outbox_id);

ALTER TABLE ONLY julia.followup_preferences
    ADD CONSTRAINT followup_preferences_pkey PRIMARY KEY (conversation_id, c2s_lead_id);

ALTER TABLE ONLY julia.followup_tags
    ADD CONSTRAINT followup_tags_pkey PRIMARY KEY (reason);

ALTER TABLE ONLY julia.followup_tags
    ADD CONSTRAINT followup_tags_tag_name_key UNIQUE (tag_name);

ALTER TABLE ONLY julia.memory_receipts
    ADD CONSTRAINT memory_receipts_pkey PRIMARY KEY (conversation_key, event_key);

ALTER TABLE ONLY julia.module_capabilities
    ADD CONSTRAINT module_capabilities_pkey PRIMARY KEY (module_id, module_version, capability_id);

ALTER TABLE ONLY julia.module_versions
    ADD CONSTRAINT module_versions_pkey PRIMARY KEY (module_id, version);

ALTER TABLE ONLY julia.modules
    ADD CONSTRAINT modules_pkey PRIMARY KEY (id);

ALTER TABLE ONLY julia.routing_logs
    ADD CONSTRAINT routing_logs_pkey PRIMARY KEY (id);

ALTER TABLE ONLY julia.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);

ALTER TABLE ONLY julia.settings
    ADD CONSTRAINT settings_pkey PRIMARY KEY (id);

ALTER TABLE ONLY julia.tool_logs
    ADD CONSTRAINT tool_logs_pkey PRIMARY KEY (id);

ALTER TABLE ONLY julia.turns
    ADD CONSTRAINT turns_pkey PRIMARY KEY (conversation_key, event_key);

ALTER TABLE ONLY public.n8n_chat_histories
    ADD CONSTRAINT n8n_chat_histories_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.n8n_vectors_empreendimentos
    ADD CONSTRAINT n8n_vectors_empreendimentos_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.sdr_c2s_history_queue
    ADD CONSTRAINT sdr_c2s_history_queue_pkey PRIMARY KEY (external_id);

ALTER TABLE ONLY public.sdr_conversations
    ADD CONSTRAINT sdr_conversations_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.sdr_conversations
    ADD CONSTRAINT sdr_conversations_session_name_phone_key UNIQUE (session_name, phone);

ALTER TABLE ONLY public.sdr_events
    ADD CONSTRAINT sdr_events_event_key_key UNIQUE (event_key);

ALTER TABLE ONLY public.sdr_events
    ADD CONSTRAINT sdr_events_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.sdr_messages
    ADD CONSTRAINT sdr_messages_external_id_key UNIQUE (external_id);

ALTER TABLE ONLY public.sdr_messages
    ADD CONSTRAINT sdr_messages_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.sdr_outbox
    ADD CONSTRAINT sdr_outbox_event_key_key UNIQUE (event_key);

ALTER TABLE ONLY public.sdr_outbox
    ADD CONSTRAINT sdr_outbox_pkey PRIMARY KEY (id);

CREATE INDEX julia_conversation_id_idx ON julia.conversation_state USING btree (conversation_id);

CREATE INDEX julia_routing_turn_idx ON julia.routing_logs USING btree (conversation_key, event_key, created_at);

CREATE INDEX sdr_c2s_history_queue_pending_idx ON public.sdr_c2s_history_queue USING btree (next_attempt_at, created_at) WHERE (status = ANY (ARRAY['pending'::text, 'retryable'::text]));

CREATE INDEX sdr_conversations_idle_idx ON public.sdr_conversations USING btree (status, last_outbound_at);

CREATE INDEX sdr_conversations_lead_idx ON public.sdr_conversations USING btree (c2s_lead_id);

CREATE TRIGGER julia_immutable_capabilities BEFORE INSERT OR DELETE OR UPDATE ON julia.module_capabilities FOR EACH ROW EXECUTE FUNCTION julia.guard_published_version();

CREATE TRIGGER julia_immutable_version BEFORE DELETE OR UPDATE ON julia.module_versions FOR EACH ROW EXECUTE FUNCTION julia.guard_published_version();

CREATE TRIGGER guard_proactive_owner BEFORE INSERT OR UPDATE ON public.sdr_conversations FOR EACH ROW EXECUTE FUNCTION julia.guard_proactive_owner();

CREATE TRIGGER julia_contact_signal BEFORE INSERT ON public.sdr_events FOR EACH ROW EXECUTE FUNCTION julia.capture_contact_signal();

CREATE TRIGGER julia_followup_exhausted AFTER UPDATE OF status ON public.sdr_outbox FOR EACH ROW EXECUTE FUNCTION julia.mark_followup_exhausted();

ALTER TABLE ONLY julia.conversation_state
    ADD CONSTRAINT conversation_state_active_module_id_active_module_version_fkey FOREIGN KEY (active_module_id, active_module_version) REFERENCES julia.module_versions(module_id, version);

ALTER TABLE ONLY julia.conversation_state
    ADD CONSTRAINT conversation_state_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.sdr_conversations(id);

ALTER TABLE ONLY julia.delivery_checks
    ADD CONSTRAINT delivery_checks_outbox_id_fkey FOREIGN KEY (outbox_id) REFERENCES public.sdr_outbox(id);

ALTER TABLE ONLY julia.followup_preferences
    ADD CONSTRAINT followup_preferences_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.sdr_conversations(id);

ALTER TABLE ONLY julia.modules
    ADD CONSTRAINT julia_published_version_fk FOREIGN KEY (id, published_version) REFERENCES julia.module_versions(module_id, version) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY julia.memory_receipts
    ADD CONSTRAINT memory_receipts_conversation_key_event_key_fkey FOREIGN KEY (conversation_key, event_key) REFERENCES julia.turns(conversation_key, event_key);

ALTER TABLE ONLY julia.module_capabilities
    ADD CONSTRAINT module_capabilities_capability_id_fkey FOREIGN KEY (capability_id) REFERENCES julia.capabilities(id);

ALTER TABLE ONLY julia.module_capabilities
    ADD CONSTRAINT module_capabilities_module_id_module_version_fkey FOREIGN KEY (module_id, module_version) REFERENCES julia.module_versions(module_id, version);

ALTER TABLE ONLY julia.module_versions
    ADD CONSTRAINT module_versions_module_id_fkey FOREIGN KEY (module_id) REFERENCES julia.modules(id);

ALTER TABLE ONLY julia.routing_logs
    ADD CONSTRAINT routing_logs_conversation_key_event_key_fkey FOREIGN KEY (conversation_key, event_key) REFERENCES julia.turns(conversation_key, event_key);

ALTER TABLE ONLY julia.settings
    ADD CONSTRAINT settings_default_inbound_seller_id_fkey FOREIGN KEY (default_inbound_seller_id) REFERENCES julia.allowed_sellers(seller_id);

ALTER TABLE ONLY julia.settings
    ADD CONSTRAINT settings_default_module_id_fkey FOREIGN KEY (default_module_id) REFERENCES julia.modules(id);

ALTER TABLE ONLY julia.settings
    ADD CONSTRAINT settings_notification_seller_id_fkey FOREIGN KEY (notification_seller_id) REFERENCES julia.allowed_sellers(seller_id);

ALTER TABLE ONLY julia.tool_logs
    ADD CONSTRAINT tool_logs_conversation_key_event_key_fkey FOREIGN KEY (conversation_key, event_key) REFERENCES julia.turns(conversation_key, event_key);

ALTER TABLE ONLY julia.turns
    ADD CONSTRAINT turns_conversation_key_fkey FOREIGN KEY (conversation_key) REFERENCES julia.conversation_state(conversation_key);

ALTER TABLE ONLY julia.turns
    ADD CONSTRAINT turns_module_id_module_version_fkey FOREIGN KEY (module_id, module_version) REFERENCES julia.module_versions(module_id, version);

ALTER TABLE ONLY public.sdr_events
    ADD CONSTRAINT sdr_events_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.sdr_conversations(id);

ALTER TABLE ONLY public.sdr_messages
    ADD CONSTRAINT sdr_messages_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.sdr_conversations(id);

ALTER TABLE ONLY public.sdr_outbox
    ADD CONSTRAINT sdr_outbox_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.sdr_conversations(id);

