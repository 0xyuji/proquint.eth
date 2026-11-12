interface ReserveAlertProps {
  count: number
}

export function ReserveAlert({ count }: ReserveAlertProps) {
  return (
    <div
      style={{
        padding: '1rem',
        backgroundColor: 'color-mix(in srgb, var(--primary) 8%, transparent)',
        border: '1px solid color-mix(in srgb, var(--primary) 30%, transparent)',
        borderRadius: '6px',
        marginBottom: '1.5rem',
        fontSize: '0.9rem',
      }}
    >
      ℹ️ <strong>Reserve names:</strong> you own {count} reserve name{count > 1 ? 's' : ''} — set one as primary, transfer, or reject it below.
    </div>
  )
}
