/** A drawing the user sent from the app with a comment or a reply. Opens full size in a new tab. */
export function SketchImage({ name }: { name: string }) {
  const src = `/api/sketches/${encodeURIComponent(name)}`;
  return (
    <a className="sketch-image" href={src} target="_blank" rel="noreferrer">
      <img src={src} alt="Your drawing" loading="lazy" />
    </a>
  );
}
