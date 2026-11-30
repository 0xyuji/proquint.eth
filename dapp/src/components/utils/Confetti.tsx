import { useState } from 'react'

export function Confetti() {
  const [pieces] = useState(() => Array.from({ length: 50 }, (_, i) => ({
    left: `${Math.random() * 100}%`,
    animation: `fall ${2 + Math.random() * 3}s linear ${Math.random() * 2}s infinite`,
    rotation: `rotate(${Math.random() * 360}deg)`,
    color: ['#FFD700', '#FF6B6B', '#4ECDC4', '#45B7D1', '#FFA07A'][i % 5],
  })))
  return (
    <div style={{
      position: 'fixed',
      top: 0,
      left: 0,
      width: '100%',
      height: '100%',
      pointerEvents: 'none',
      zIndex: 9999,
      overflow: 'hidden'
    }}>
      {pieces.map((piece, i) => (
        <div
          key={i}
          style={{
            position: 'absolute',
            top: '-10px',
            left: piece.left,
            width: '10px',
            height: '10px',
            backgroundColor: piece.color,
            opacity: 0.8,
            borderRadius: '50%',
            animation: piece.animation,
            transform: piece.rotation
          }}
        />
      ))}
      <style>{`
        @keyframes fall {
          to {
            transform: translateY(100vh) rotate(720deg);
            opacity: 0;
          }
        }
      `}</style>
    </div>
  )
}
