import {useRef} from 'react';
import useBaseUrl from '@docusaurus/useBaseUrl';
import styles from './DocFigure.module.css';

type Props = {
  src: string;
  alt: string;
  caption?: string;
};

export default function DocFigure({src, alt, caption}: Props) {
  const url = useBaseUrl(src);
  const dialog = useRef<HTMLDialogElement>(null);

  return (
    <figure className={styles.figure}>
      <a
        href={url}
        className={styles.thumbnail}
        aria-label={`Enlarge: ${alt}`}
        aria-haspopup="dialog"
        onClick={(event) => {
          if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
          if (!dialog.current?.showModal) return;
          event.preventDefault();
          dialog.current.showModal();
        }}>
        <img src={url} alt={alt} loading="lazy" />
        <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8">
          <path d="M4 10V4h6m4 0h6v6m0 4v6h-6m-4 0H4v-6" />
        </svg>
      </a>
      {caption && <figcaption>{caption}</figcaption>}
      <dialog ref={dialog} className={styles.dialog} aria-label={alt}
        onClick={(event) => {
          if (event.target === event.currentTarget) dialog.current?.close();
        }}>
        <div className={styles.bar}>
          <a href={url} target="_blank" rel="noopener noreferrer">Open original</a>
          <button type="button" onClick={() => dialog.current?.close()}>Close</button>
        </div>
        <div className={styles.viewport} role="region" aria-label="Enlarged image" tabIndex={0}>
          <img src={url} alt={alt} loading="lazy" />
        </div>
      </dialog>
    </figure>
  );
}
