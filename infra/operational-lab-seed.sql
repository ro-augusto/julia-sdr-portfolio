BEGIN;
INSERT INTO julia.allowed_sellers (seller_id, seller_name)
VALUES ('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'Corretor de teste');

INSERT INTO julia.modules (id, name, enabled, published_version)
VALUES ('intake', 'Atendimento inicial de teste', true, 1);
INSERT INTO julia.module_versions (module_id, version, status, description, instructions, output_schema)
VALUES ('intake', 1, 'draft', 'Qualificar a busca do cliente',
        'Faça uma pergunta breve. Se o cliente pedir um corretor, solicite repasse.',
        '{"type":"object","required":["reply"],"properties":{"reply":{"type":"string"}}}');
INSERT INTO julia.settings (default_module_id, default_inbound_seller_id, notification_seller_id)
VALUES ('intake', 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');
INSERT INTO julia.capabilities
  (id, name, description, kind, implementation_id, parameters_schema, enabled)
VALUES ('search_properties', 'Consulta de imóveis', 'Busca no catálogo fictício',
        'retrieval', 'pgvector_properties_v1',
        '{"type":"object","required":["query"],"additionalProperties":false,"properties":{"query":{"type":"string","minLength":1}}}',
        true);
INSERT INTO julia.module_capabilities (module_id,module_version,capability_id)
VALUES ('intake', 1, 'search_properties');
UPDATE julia.module_versions SET status='published', published_at=now() WHERE module_id='intake' AND version=1;
INSERT INTO public.n8n_vectors_empreendimentos (text,metadata,embedding)
VALUES ('Edifício Horizonte: 73 m² de área privativa.', '{"fixture":true}', '[1,0,0]');
COMMIT;
