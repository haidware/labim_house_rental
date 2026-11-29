-- Apply in the dedicated rental Supabase SQL Editor to enable staff-managed refunds.

ALTER TABLE public.rental_inspection_requests
    ADD COLUMN IF NOT EXISTS refund_status varchar(20) NOT NULL DEFAULT 'not_requested',
    ADD COLUMN IF NOT EXISTS refund_reference varchar(100),
    ADD COLUMN IF NOT EXISTS refund_notes text NOT NULL DEFAULT '';

CREATE UNIQUE INDEX IF NOT EXISTS rental_inspection_refund_reference_idx
    ON public.rental_inspection_requests (refund_reference)
    WHERE refund_reference IS NOT NULL;
