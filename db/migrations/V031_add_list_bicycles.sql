-- V031: staff lookup of bicycles (read-only).
--
-- Staff know a bicycle by the identifier on its frame (BIKE-REG-001), but transfers, maintenance,
-- fault reports and movement history take the numeric bicycle_id, and the application role cannot
-- read the bicycle table. list_bicycles gives staff the missing step: find bicycles by identifier,
-- station or type and see where each one is. It changes no data and writes no audit entry.
--
-- Error codes: 42501 caller is not staff, 22023 invalid filter or paging argument.

CREATE FUNCTION bicycle_rental.list_bicycles(
    p_actor_id     bigint,
    p_identifier   text    DEFAULT NULL,
    p_station_id   bigint  DEFAULT NULL,
    p_bicycle_type text    DEFAULT NULL,
    p_limit        integer DEFAULT 50,
    p_offset       integer DEFAULT 0)
RETURNS TABLE (
    bicycle_id         bigint,
    identifier         text,
    bicycle_type       text,
    maintenance_state  text,
    placement          text,
    current_station_id bigint,
    station_name       text,
    current_provider_id bigint,
    battery_percentage smallint)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = bicycle_rental, public, pg_temp
AS $$
DECLARE
    v_identifier text := nullif(trim_ws(p_identifier), '');
BEGIN
    PERFORM require_staff(p_actor_id);

    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 200
       OR p_offset IS NULL OR p_offset < 0 THEN
        RAISE EXCEPTION 'limit must be 1..200 and offset must not be negative' USING ERRCODE = '22023';
    END IF;
    IF p_bicycle_type IS NOT NULL AND p_bicycle_type NOT IN ('regular', 'electric') THEN
        RAISE EXCEPTION 'bicycle type must be regular or electric' USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT b.bicycle_id,
           b.identifier::text,
           b.bicycle_type::text,
           b.maintenance_state::text,
           b.placement::text,
           b.current_station_id,
           s.name::text,
           b.current_provider_id,
           e.battery_percentage
      FROM bicycle b
      LEFT JOIN station s          ON s.station_id = b.current_station_id
      LEFT JOIN electric_bicycle e ON e.bicycle_id = b.bicycle_id
     WHERE (v_identifier   IS NULL OR lower(b.identifier::text) = lower(v_identifier))
       AND (p_station_id   IS NULL OR b.current_station_id = p_station_id)
       AND (p_bicycle_type IS NULL OR b.bicycle_type::text = p_bicycle_type)
     ORDER BY b.bicycle_id
     LIMIT p_limit OFFSET p_offset;
END $$;

-- Closed to PUBLIC by the default privileges from V022; only the application role may call it.
REVOKE ALL ON FUNCTION bicycle_rental.list_bicycles(bigint, text, bigint, text, integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bicycle_rental.list_bicycles(bigint, text, bigint, text, integer, integer) TO bicycle_app;
