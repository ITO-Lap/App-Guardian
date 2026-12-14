BEGIN;

-- Maps an Endpoint Central patch/product name to an application the tenant has approved. Only mapped,
-- approved apps are ever offered to a Mac from Endpoint Central.
CREATE TABLE endpoint_central_app_map (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  application_id uuid NOT NULL REFERENCES applications(id),
  match_name text NOT NULL CHECK (length(match_name) BETWEEN 2 AND 200),
  created_by text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, application_id, match_name)
);

COMMIT;
