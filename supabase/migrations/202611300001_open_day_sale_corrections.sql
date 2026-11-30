alter type public.audit_action add value if not exists 'item_added';
alter type public.audit_action add value if not exists 'payment_method_changed';
alter type public.audit_action add value if not exists 'sale_position_changed';
