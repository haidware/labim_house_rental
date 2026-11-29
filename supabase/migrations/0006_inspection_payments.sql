-- Apply in the dedicated rental Supabase SQL Editor before deploying the
-- Paystack-gated inspection-request flow.

ALTER TABLE public.rental_inspection_requests
    ADD COLUMN IF NOT EXISTS payment_reference varchar(100),
    ADD COLUMN IF NOT EXISTS payment_amount_kobo integer,
    ADD COLUMN IF NOT EXISTS payment_currency varchar(3) NOT NULL DEFAULT '';

CREATE UNIQUE INDEX IF NOT EXISTS rental_inspection_payment_reference_idx
    ON public.rental_inspection_requests (payment_reference)
    WHERE payment_reference IS NOT NULL;
