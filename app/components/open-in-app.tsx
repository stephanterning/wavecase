export function OpenInApp({ url }: { url: string }) {
  const query = new URLSearchParams({ url });
  return (
    <p>
      <a className="muted" href={`wavecase://open?${query}`}>
        Open in Wavecase app
      </a>
    </p>
  );
}
