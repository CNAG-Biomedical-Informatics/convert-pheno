import { version } from '../../package.json'
import Modal from './Modal'

export default function About({ onClose }: { onClose: () => void }) {
  return <Modal title="About Convert-Pheno" className="about-dialog" onClose={onClose}>
    <div className="about-identity">
      <img src="/convert-pheno-mark.svg" width="72" height="72" alt="" />
      <div>
        <strong>Desktop version {version}</strong>
        <p>Clinical and phenotypic data conversion</p>
      </div>
    </div>
    <h3>Components</h3>
    <dl>
      <dt>Convert-Pheno</dt><dd>Core conversion engine</dd>
      <dt>Tauri (Rust)</dt><dd>Native desktop integration</dd>
      <dt>React</dt><dd>User interface</dd>
      <dt>Mojolicious</dt><dd>Local API service</dd>
      <dt>SQLite</dt><dd>Terminology databases</dd>
      <dt>CodeMirror</dt><dd>Mapping editor</dd>
      <dt>Lucide</dt><dd>Interface icons</dd>
      <dt>Papa Parse</dt><dd>CSV previews</dd>
      <dt>fflate</dt><dd>ZIP handling</dd>
      <dt>TypeScript and Vite</dt><dd>Frontend build</dd>
    </dl>
    <footer>
      Manuel Rueda, CNAG &middot; Artistic License 2.0
      <small>Third-party components retain their own licenses.</small>
    </footer>
  </Modal>
}
