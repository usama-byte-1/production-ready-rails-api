SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: app; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA app;


--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: activate_job_organization_context(uuid); Type: FUNCTION; Schema: app; Owner: -
--

CREATE FUNCTION app.activate_job_organization_context(p_organization_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app'
    AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.organizations
    WHERE id = p_organization_id AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'active organization is required for a tenant job'
      USING ERRCODE = '42501';
  END IF;

  PERFORM set_config('app.current_organization_id', p_organization_id::text, true);
  PERFORM set_config('app.context_kind', 'job', true);
END;
$$;


--
-- Name: activate_organization_context(uuid); Type: FUNCTION; Schema: app; Owner: -
--

CREATE FUNCTION app.activate_organization_context(p_organization_id uuid) RETURNS TABLE(membership_id uuid, organization_id uuid, user_id uuid, membership_role text, membership_state text)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app'
    AS $$
DECLARE
  authenticated_user_id uuid := app.current_user_id();
  selected_membership public.memberships%ROWTYPE;
BEGIN
  IF authenticated_user_id IS NULL THEN
    RAISE EXCEPTION 'authenticated user context is required'
      USING ERRCODE = '42501';
  END IF;

  SELECT memberships.* INTO selected_membership
  FROM public.memberships
  INNER JOIN public.organizations
    ON organizations.id = memberships.organization_id
  INNER JOIN public.users
    ON users.id = memberships.user_id
  WHERE memberships.user_id = authenticated_user_id
    AND memberships.organization_id = p_organization_id
    AND memberships.state = 'active'
    AND organizations.status = 'active'
    AND users.status = 'active'
    AND users.email_verified_at IS NOT NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'active organization membership is required'
      USING ERRCODE = '42501';
  END IF;

  PERFORM set_config('app.current_organization_id', p_organization_id::text, true);
  PERFORM set_config('app.context_kind', 'request', true);

  RETURN QUERY SELECT
    selected_membership.id,
    selected_membership.organization_id,
    selected_membership.user_id,
    selected_membership.role::text,
    selected_membership.state::text;
END;
$$;


--
-- Name: create_organization_with_owner(uuid, text, text); Type: FUNCTION; Schema: app; Owner: -
--

CREATE FUNCTION app.create_organization_with_owner(p_user_id uuid, p_name text, p_slug text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app'
    AS $_$
DECLARE
  new_organization_id uuid := public.gen_random_uuid();
  normalized_name text := btrim(p_name);
  normalized_slug text := lower(btrim(p_slug));
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.users
    WHERE id = p_user_id AND status = 'active' AND email_verified_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'a verified active user is required to create an organization'
      USING ERRCODE = '42501';
  END IF;

  IF normalized_name = '' OR char_length(normalized_name) > 120 THEN
    RAISE EXCEPTION 'organization name must be between 1 and 120 characters'
      USING ERRCODE = '22023';
  END IF;

  IF normalized_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' OR char_length(normalized_slug) > 63 THEN
    RAISE EXCEPTION 'organization slug is invalid'
      USING ERRCODE = '22023';
  END IF;

  PERFORM set_config('app.current_user_id', p_user_id::text, true);
  PERFORM set_config('app.current_organization_id', new_organization_id::text, true);
  PERFORM set_config('app.context_kind', 'request', true);

  INSERT INTO public.organizations (id, name, slug, plan, status, created_at, updated_at)
  VALUES (new_organization_id, normalized_name, normalized_slug, 'free', 'active', clock_timestamp(), clock_timestamp());

  INSERT INTO public.memberships (id, organization_id, user_id, role, state, created_at, updated_at)
  VALUES (public.gen_random_uuid(), new_organization_id, p_user_id, 'owner', 'active', clock_timestamp(), clock_timestamp());

  RETURN new_organization_id;
END;
$_$;


--
-- Name: current_organization_id(); Type: FUNCTION; Schema: app; Owner: -
--

CREATE FUNCTION app.current_organization_id() RETURNS uuid
    LANGUAGE plpgsql STABLE
    AS $_$
DECLARE
  configured_organization_id text := current_setting('app.current_organization_id', true);
BEGIN
  IF configured_organization_id IS NULL
    OR configured_organization_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN NULL;
  END IF;

  RETURN configured_organization_id::uuid;
END;
$_$;


--
-- Name: current_user_id(); Type: FUNCTION; Schema: app; Owner: -
--

CREATE FUNCTION app.current_user_id() RETURNS uuid
    LANGUAGE plpgsql STABLE
    SET search_path TO 'pg_catalog', 'app'
    AS $_$
DECLARE
  configured_user_id text := current_setting('app.current_user_id', true);
BEGIN
  IF configured_user_id IS NULL
    OR configured_user_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN NULL;
  END IF;

  RETURN configured_user_id::uuid;
END;
$_$;


--
-- Name: expire_stale_pending_invitations(); Type: FUNCTION; Schema: app; Owner: -
--

CREATE FUNCTION app.expire_stale_pending_invitations() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app'
    AS $$
BEGIN
  UPDATE public.organization_invitations
  SET status = 'expired', updated_at = clock_timestamp()
  WHERE organization_id = NEW.organization_id
    AND email = NEW.email
    AND status = 'pending'
    AND expires_at <= clock_timestamp();

  RETURN NEW;
END;
$$;


--
-- Name: list_accessible_organizations(); Type: FUNCTION; Schema: app; Owner: -
--

CREATE FUNCTION app.list_accessible_organizations() RETURNS TABLE(id uuid, name text, slug text)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app'
    AS $$
  SELECT organizations.id, organizations.name, organizations.slug
  FROM public.organizations
  INNER JOIN public.memberships
    ON memberships.organization_id = organizations.id
  INNER JOIN public.users
    ON users.id = memberships.user_id
  WHERE memberships.user_id = app.current_user_id()
    AND memberships.state = 'active'
    AND organizations.status = 'active'
    AND users.status = 'active'
    AND users.email_verified_at IS NOT NULL
  ORDER BY organizations.name, organizations.id;
$$;


--
-- Name: prevent_last_active_owner_removal(); Type: FUNCTION; Schema: app; Owner: -
--

CREATE FUNCTION app.prevent_last_active_owner_removal() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app'
    AS $$
BEGIN
  IF OLD.role <> 'owner' OR OLD.state <> 'active' THEN
    RETURN NULL;
  END IF;

  IF TG_OP <> 'DELETE' AND NEW.organization_id = OLD.organization_id
    AND NEW.role = 'owner' AND NEW.state = 'active' THEN
    RETURN NULL;
  END IF;

  PERFORM id
  FROM public.organizations
  WHERE id = OLD.organization_id
  FOR UPDATE;

  IF NOT EXISTS (
    SELECT 1
    FROM public.memberships
    WHERE organization_id = OLD.organization_id
      AND id <> OLD.id
      AND role = 'owner'
      AND state = 'active'
  ) THEN
    RAISE EXCEPTION 'an organization must retain at least one active owner'
      USING ERRCODE = '23514';
  END IF;

  RETURN NULL;
END;
$$;


--
-- Name: redeem_organization_invitation(uuid, bytea); Type: FUNCTION; Schema: app; Owner: -
--

CREATE FUNCTION app.redeem_organization_invitation(p_user_id uuid, p_token_digest bytea) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'app'
    AS $$
DECLARE
  invitation public.organization_invitations%ROWTYPE;
  user_email text;
BEGIN
  SELECT email INTO user_email
  FROM public.users
  WHERE id = p_user_id AND status = 'active' AND email_verified_at IS NOT NULL;

  IF user_email IS NULL THEN
    RAISE EXCEPTION 'a verified active user is required to redeem an invitation'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO invitation
  FROM public.organization_invitations
  WHERE token_digest = p_token_digest
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'invitation cannot be redeemed'
      USING ERRCODE = '42501';
  END IF;

  IF invitation.status = 'pending' AND invitation.expires_at <= clock_timestamp() THEN
    UPDATE public.organization_invitations
    SET status = 'expired', updated_at = clock_timestamp()
    WHERE id = invitation.id;
    RETURN NULL;
  END IF;

  IF invitation.status <> 'pending'
    OR invitation.revoked_at IS NOT NULL
    OR invitation.email <> user_email THEN
    RAISE EXCEPTION 'invitation cannot be redeemed'
      USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.memberships (id, organization_id, user_id, role, state, created_at, updated_at)
  VALUES (public.gen_random_uuid(), invitation.organization_id, p_user_id, invitation.role, 'active', clock_timestamp(), clock_timestamp())
  ON CONFLICT (organization_id, user_id)
  DO UPDATE SET
    role = CASE
             WHEN public.memberships.state = 'active' THEN public.memberships.role
             ELSE EXCLUDED.role
           END,
    state = 'active',
    updated_at = clock_timestamp();

  UPDATE public.organization_invitations
  SET status = 'accepted', accepted_at = clock_timestamp(), updated_at = clock_timestamp()
  WHERE id = invitation.id;

  RETURN invitation.organization_id;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: access_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.access_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    session_id uuid NOT NULL,
    token_digest bytea NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL,
    revoked_at timestamp(6) without time zone,
    last_used_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT access_tokens_digest_length CHECK ((octet_length(token_digest) = 32))
);


--
-- Name: ar_internal_metadata; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ar_internal_metadata (
    key character varying NOT NULL,
    value character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: email_verification_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.email_verification_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    token_digest bytea NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL,
    used_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT email_verification_tokens_digest_length CHECK ((octet_length(token_digest) = 32))
);


--
-- Name: memberships; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.memberships (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role character varying NOT NULL,
    state character varying DEFAULT 'active'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT memberships_role_valid CHECK (((role)::text = ANY (ARRAY[('owner'::character varying)::text, ('admin'::character varying)::text, ('member'::character varying)::text, ('viewer'::character varying)::text]))),
    CONSTRAINT memberships_state_valid CHECK (((state)::text = ANY (ARRAY[('active'::character varying)::text, ('suspended'::character varying)::text, ('removed'::character varying)::text])))
);

ALTER TABLE ONLY public.memberships FORCE ROW LEVEL SECURITY;


--
-- Name: organization_invitations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.organization_invitations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    email character varying NOT NULL,
    role character varying NOT NULL,
    token_digest bytea NOT NULL,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    invited_by_membership_id uuid NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL,
    accepted_at timestamp(6) without time zone,
    revoked_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    delivery_token_ciphertext text,
    delivery_sent_at timestamp(6) without time zone,
    CONSTRAINT invitations_digest_length CHECK ((octet_length(token_digest) = 32)),
    CONSTRAINT invitations_email_normalized CHECK (((email)::text = lower((email)::text))),
    CONSTRAINT invitations_lifecycle_timestamps_valid CHECK (((((status)::text = 'accepted'::text) AND (accepted_at IS NOT NULL) AND (revoked_at IS NULL)) OR (((status)::text = 'revoked'::text) AND (accepted_at IS NULL) AND (revoked_at IS NOT NULL)) OR (((status)::text = ANY (ARRAY[('pending'::character varying)::text, ('expired'::character varying)::text])) AND (accepted_at IS NULL) AND (revoked_at IS NULL)))),
    CONSTRAINT invitations_role_valid CHECK (((role)::text = ANY (ARRAY[('admin'::character varying)::text, ('member'::character varying)::text, ('viewer'::character varying)::text]))),
    CONSTRAINT invitations_status_valid CHECK (((status)::text = ANY (ARRAY[('pending'::character varying)::text, ('accepted'::character varying)::text, ('revoked'::character varying)::text, ('expired'::character varying)::text])))
);

ALTER TABLE ONLY public.organization_invitations FORCE ROW LEVEL SECURITY;


--
-- Name: organizations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.organizations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name character varying NOT NULL,
    slug character varying NOT NULL,
    plan character varying DEFAULT 'free'::character varying NOT NULL,
    status character varying DEFAULT 'active'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT organizations_status_valid CHECK (((status)::text = ANY (ARRAY[('active'::character varying)::text, ('suspended'::character varying)::text, ('archived'::character varying)::text])))
);

ALTER TABLE ONLY public.organizations FORCE ROW LEVEL SECURITY;


--
-- Name: password_reset_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.password_reset_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    token_digest bytea NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL,
    used_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT password_reset_tokens_digest_length CHECK ((octet_length(token_digest) = 32))
);


--
-- Name: projects; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.projects (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    created_by_membership_id uuid NOT NULL,
    name character varying NOT NULL,
    description text,
    status character varying DEFAULT 'active'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT projects_status_valid CHECK (((status)::text = ANY (ARRAY[('active'::character varying)::text, ('archived'::character varying)::text])))
);

ALTER TABLE ONLY public.projects FORCE ROW LEVEL SECURITY;


--
-- Name: refresh_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.refresh_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    session_id uuid NOT NULL,
    token_digest bytea NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL,
    consumed_at timestamp(6) without time zone,
    revoked_at timestamp(6) without time zone,
    replaced_by_id uuid,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT refresh_tokens_digest_length CHECK ((octet_length(token_digest) = 32)),
    CONSTRAINT refresh_tokens_state_consistent CHECK ((((consumed_at IS NULL) = (replaced_by_id IS NULL)) AND ((replaced_by_id IS NULL) OR (replaced_by_id <> id))))
);


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sessions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    revoked_at timestamp(6) without time zone,
    reuse_detected_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email character varying NOT NULL,
    password_digest character varying NOT NULL,
    email_verified_at timestamp(6) without time zone,
    status character varying DEFAULT 'active'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT users_email_normalized CHECK (((email)::text = lower((email)::text))),
    CONSTRAINT users_status_valid CHECK (((status)::text = ANY (ARRAY[('active'::character varying)::text, ('suspended'::character varying)::text, ('inactive'::character varying)::text])))
);


--
-- Name: access_tokens access_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.access_tokens
    ADD CONSTRAINT access_tokens_pkey PRIMARY KEY (id);


--
-- Name: ar_internal_metadata ar_internal_metadata_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ar_internal_metadata
    ADD CONSTRAINT ar_internal_metadata_pkey PRIMARY KEY (key);


--
-- Name: email_verification_tokens email_verification_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_verification_tokens
    ADD CONSTRAINT email_verification_tokens_pkey PRIMARY KEY (id);


--
-- Name: memberships memberships_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT memberships_pkey PRIMARY KEY (id);


--
-- Name: organization_invitations organization_invitations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organization_invitations
    ADD CONSTRAINT organization_invitations_pkey PRIMARY KEY (id);


--
-- Name: organizations organizations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organizations
    ADD CONSTRAINT organizations_pkey PRIMARY KEY (id);


--
-- Name: password_reset_tokens password_reset_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_reset_tokens
    ADD CONSTRAINT password_reset_tokens_pkey PRIMARY KEY (id);


--
-- Name: projects projects_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT projects_pkey PRIMARY KEY (id);


--
-- Name: refresh_tokens refresh_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.refresh_tokens
    ADD CONSTRAINT refresh_tokens_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: index_access_tokens_on_session_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_access_tokens_on_session_id ON public.access_tokens USING btree (session_id);


--
-- Name: index_access_tokens_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_access_tokens_on_token_digest ON public.access_tokens USING btree (token_digest);


--
-- Name: index_access_tokens_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_access_tokens_on_user_id ON public.access_tokens USING btree (user_id);


--
-- Name: index_access_tokens_on_user_id_and_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_access_tokens_on_user_id_and_expires_at ON public.access_tokens USING btree (user_id, expires_at);


--
-- Name: index_email_verification_tokens_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_email_verification_tokens_on_token_digest ON public.email_verification_tokens USING btree (token_digest);


--
-- Name: index_email_verification_tokens_on_user_id_and_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_email_verification_tokens_on_user_id_and_expires_at ON public.email_verification_tokens USING btree (user_id, expires_at);


--
-- Name: index_memberships_on_organization_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_memberships_on_organization_id ON public.memberships USING btree (organization_id);


--
-- Name: index_memberships_on_organization_id_and_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_memberships_on_organization_id_and_id ON public.memberships USING btree (organization_id, id);


--
-- Name: index_memberships_on_organization_id_and_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_memberships_on_organization_id_and_user_id ON public.memberships USING btree (organization_id, user_id);


--
-- Name: index_memberships_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_memberships_on_user_id ON public.memberships USING btree (user_id);


--
-- Name: index_memberships_on_user_id_and_state; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_memberships_on_user_id_and_state ON public.memberships USING btree (user_id, state);


--
-- Name: index_organization_invitations_on_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_organization_invitations_on_expires_at ON public.organization_invitations USING btree (expires_at);


--
-- Name: index_organization_invitations_on_organization_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_organization_invitations_on_organization_id ON public.organization_invitations USING btree (organization_id);


--
-- Name: index_organization_invitations_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_organization_invitations_on_token_digest ON public.organization_invitations USING btree (token_digest);


--
-- Name: index_organizations_on_slug; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_organizations_on_slug ON public.organizations USING btree (slug);


--
-- Name: index_password_reset_tokens_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_password_reset_tokens_on_token_digest ON public.password_reset_tokens USING btree (token_digest);


--
-- Name: index_password_reset_tokens_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_password_reset_tokens_on_user_id ON public.password_reset_tokens USING btree (user_id);


--
-- Name: index_password_reset_tokens_on_user_id_and_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_password_reset_tokens_on_user_id_and_expires_at ON public.password_reset_tokens USING btree (user_id, expires_at);


--
-- Name: index_pending_invitations_on_org_and_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_pending_invitations_on_org_and_email ON public.organization_invitations USING btree (organization_id, email) WHERE ((status)::text = 'pending'::text);


--
-- Name: index_projects_on_organization_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_projects_on_organization_id ON public.projects USING btree (organization_id);


--
-- Name: index_projects_on_organization_id_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_projects_on_organization_id_and_created_at ON public.projects USING btree (organization_id, created_at);


--
-- Name: index_projects_on_organization_id_and_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_projects_on_organization_id_and_status ON public.projects USING btree (organization_id, status);


--
-- Name: index_refresh_tokens_on_session_and_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_refresh_tokens_on_session_and_id ON public.refresh_tokens USING btree (session_id, id);


--
-- Name: index_refresh_tokens_on_session_and_replacement; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_refresh_tokens_on_session_and_replacement ON public.refresh_tokens USING btree (session_id, replaced_by_id) WHERE (replaced_by_id IS NOT NULL);


--
-- Name: index_refresh_tokens_on_session_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_refresh_tokens_on_session_id ON public.refresh_tokens USING btree (session_id);


--
-- Name: index_refresh_tokens_on_session_id_and_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_refresh_tokens_on_session_id_and_expires_at ON public.refresh_tokens USING btree (session_id, expires_at);


--
-- Name: index_refresh_tokens_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_refresh_tokens_on_token_digest ON public.refresh_tokens USING btree (token_digest);


--
-- Name: index_sessions_on_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sessions_on_expires_at ON public.sessions USING btree (expires_at);


--
-- Name: index_sessions_on_id_and_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_sessions_on_id_and_user_id ON public.sessions USING btree (id, user_id);


--
-- Name: index_sessions_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sessions_on_user_id ON public.sessions USING btree (user_id);


--
-- Name: index_users_on_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_users_on_email ON public.users USING btree (email);


--
-- Name: organization_invitations expire_stale_pending_invitations; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER expire_stale_pending_invitations BEFORE INSERT ON public.organization_invitations FOR EACH ROW EXECUTE FUNCTION app.expire_stale_pending_invitations();


--
-- Name: memberships memberships_retain_active_owner; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER memberships_retain_active_owner AFTER DELETE OR UPDATE OF organization_id, role, state ON public.memberships DEFERRABLE INITIALLY IMMEDIATE FOR EACH ROW EXECUTE FUNCTION app.prevent_last_active_owner_removal();


--
-- Name: projects fk_rails_0f63614809; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT fk_rails_0f63614809 FOREIGN KEY (organization_id, created_by_membership_id) REFERENCES public.memberships(organization_id, id);


--
-- Name: password_reset_tokens fk_rails_1dfd31e72f; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_reset_tokens
    ADD CONSTRAINT fk_rails_1dfd31e72f FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: refresh_tokens fk_rails_1f28ccf4ce; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.refresh_tokens
    ADD CONSTRAINT fk_rails_1f28ccf4ce FOREIGN KEY (session_id) REFERENCES public.sessions(id);


--
-- Name: organization_invitations fk_rails_3046f3efef; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organization_invitations
    ADD CONSTRAINT fk_rails_3046f3efef FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: email_verification_tokens fk_rails_37a6b0cc74; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_verification_tokens
    ADD CONSTRAINT fk_rails_37a6b0cc74 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: memberships fk_rails_64267aab58; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT fk_rails_64267aab58 FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: sessions fk_rails_758836b4f0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT fk_rails_758836b4f0 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: organization_invitations fk_rails_8c80093a90; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organization_invitations
    ADD CONSTRAINT fk_rails_8c80093a90 FOREIGN KEY (organization_id, invited_by_membership_id) REFERENCES public.memberships(organization_id, id);


--
-- Name: access_tokens fk_rails_96fc070778; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.access_tokens
    ADD CONSTRAINT fk_rails_96fc070778 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: memberships fk_rails_99326fb65d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT fk_rails_99326fb65d FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: projects fk_rails_9aee26923d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT fk_rails_9aee26923d FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: access_tokens fk_rails_c2e524e0fb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.access_tokens
    ADD CONSTRAINT fk_rails_c2e524e0fb FOREIGN KEY (session_id, user_id) REFERENCES public.sessions(id, user_id);


--
-- Name: refresh_tokens refresh_tokens_same_session_replacement_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.refresh_tokens
    ADD CONSTRAINT refresh_tokens_same_session_replacement_fk FOREIGN KEY (session_id, replaced_by_id) REFERENCES public.refresh_tokens(session_id, id);


--
-- Name: memberships; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.memberships ENABLE ROW LEVEL SECURITY;

--
-- Name: memberships memberships_tenant_scope; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY memberships_tenant_scope ON public.memberships USING ((organization_id = app.current_organization_id())) WITH CHECK ((organization_id = app.current_organization_id()));


--
-- Name: organization_invitations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.organization_invitations ENABLE ROW LEVEL SECURITY;

--
-- Name: organization_invitations organization_invitations_tenant_scope; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY organization_invitations_tenant_scope ON public.organization_invitations USING ((organization_id = app.current_organization_id())) WITH CHECK ((organization_id = app.current_organization_id()));


--
-- Name: organizations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.organizations ENABLE ROW LEVEL SECURITY;

--
-- Name: organizations organizations_tenant_scope; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY organizations_tenant_scope ON public.organizations USING ((id = app.current_organization_id())) WITH CHECK ((id = app.current_organization_id()));


--
-- Name: projects; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.projects ENABLE ROW LEVEL SECURITY;

--
-- Name: projects projects_tenant_scope; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY projects_tenant_scope ON public.projects USING ((organization_id = app.current_organization_id())) WITH CHECK ((organization_id = app.current_organization_id()));


--
-- PostgreSQL database dump complete
--

SET search_path TO "$user", public;

INSERT INTO "schema_migrations" (version) VALUES
('20261215010000'),
('20261215000000'),
('20261214000000'),
('20261213000002'),
('20261213000001'),
('20261213000000'),
('20261212000001'),
('20261212000000');
