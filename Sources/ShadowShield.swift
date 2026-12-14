import Foundation
import WebKit

/// ShadowShield: invisible-while-typing leak prevention & EXIF sanitizer ported from PrivateEye
/// (without any live mascot UI). Pops up in an isolated Shadow DOM modal only to block leaks.
@MainActor
enum ShadowShield {
    static let world = WKContentWorld.world(name: "Ren ShadowShield")

    static var userScript: WKUserScript {
        WKUserScript(
            source: scriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        )
    }

    private static let scriptSource = #"""
    (() => {
      if (location.protocol !== 'http:' && location.protocol !== 'https:') return;
      if (window.__renShadowShieldInstalled) return;
      window.__renShadowShieldInstalled = true;

      // === 1. STAGE 1 TEXT SCANNER ===
      function isValidLuhn(digits) {
        const clean = digits.replace(/\D/g, '');
        if (clean.length < 13 || clean.length > 19) return false;
        let sum = 0, dbl = false;
        for (let i = clean.length - 1; i >= 0; i--) {
          let d = Number(clean[i]);
          if (dbl) { d *= 2; if (d > 9) d -= 9; }
          sum += d;
          dbl = !dbl;
        }
        return sum % 10 === 0;
      }

      const TRACKING_PARAMS = new Set([
        'igsh', 'igshid', 'si', 'fbclid', 'gclid',
        'utm_source', 'utm_medium', 'utm_campaign',
        's', 't', 'share_id', 'ref_src'
      ]);

      const PRIVATE_HOSTS = [
        'docs.google.com', 'drive.google.com', 'zoom.us', 'meet.google.com',
        'dropbox.com', 'icloud.com', 'notion.so', 'linkedin.com'
      ];

      const PATTERN_RULES = [
        {
          id: 'email', tier: 'high', label: 'Email Address',
          regex: /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/g,
          explanation: 'Directly exposes an email address that can identify you or link accounts.',
          suggestion: '[redacted email]'
        },
        {
          id: 'phone', tier: 'high', label: 'Phone Number',
          regex: /(?<!\w)(?:\+?1[-.\s]?)?\(?\d{3}\)?[-.\s]\d{3}[-.\s]\d{4}\b/g,
          explanation: 'Directly exposes a phone number.',
          suggestion: '[redacted phone]'
        },
        {
          id: 'ssn', tier: 'high', label: 'Government ID / SSN',
          regex: /\b(?!000|666|9\d{2})\d{3}-(?!00)\d{2}-(?!0000)\d{4}\b/g,
          explanation: 'Matches a U.S. Social Security Number format.',
          suggestion: '[redacted ID]'
        },
        {
          id: 'credit_card', tier: 'high', label: 'Payment Card Number',
          regex: /\b(?:\d[ -]*?){13,19}\b/g,
          explanation: 'Passes Luhn checksum validation as a payment card number.',
          suggestion: '[redacted card]',
          validate: m => isValidLuhn(m)
        },
        {
          id: 'secret_key', tier: 'high', label: 'API Key / Secret Token',
          regex: /\b(?:sk-[A-Za-z0-9_-]{20,}|AIza[0-9A-Za-z_-]{35}|ghp_[A-Za-z0-9]{36}|AKIA[0-9A-Z]{16}|xox[baprs]-[0-9A-Za-z-]{10,}|-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----)\b/g,
          explanation: 'Looks like a live API key, cloud credential, or private key.',
          suggestion: '[redacted secret]'
        },
        {
          id: 'street_address', tier: 'high', label: 'Street Address',
          regex: /\b\d{1,5}\s+(?:[NSEW]\.?\s+)?[A-Z][a-z]+(?:\s+[A-Z][a-z]+){0,2}\s+(?:St|Street|Ave|Avenue|Blvd|Boulevard|Rd|Road|Dr|Drive|Ln|Lane|Ct|Court|Way|Pl|Place|Pkwy|Parkway)\b\.?/g,
          explanation: 'Contains a specific street address that can pinpoint a residence or workplace.',
          suggestion: 'a nearby street'
        },
        {
          id: 'ipv4', tier: 'high', label: 'Public IP Address',
          regex: /\b(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\b/g,
          explanation: 'Exposes an IP address that can reveal your ISP and approximate location.',
          suggestion: '[redacted IP]',
          validate: m => !m.startsWith('127.') && !m.startsWith('192.168.') && !m.startsWith('10.') && m !== '0.0.0.0'
        },
        {
          id: 'self_name', tier: 'high', label: 'Self-Disclosed Name',
          regex: /\bmy\s+(?:real\s+|full\s+)?name\s+is\s+[a-z]{2,}(?:\s+[a-z]{2,})?\b/gi,
          explanation: 'Explicitly states your name in the text.',
          suggestion: 'I prefer to stay anonymous'
        },
        {
          id: 'flight_gate', tier: 'moderate', label: 'Real-Time Flight / Gate Location',
          regex: /\b(?:gate\s+[A-Z]\d{1,3}|flight\s+[A-Z]{2}\s?\d{2,4}|terminal\s+\d[A-Z]?)\b/gi,
          explanation: 'Real-time airport/flight details can pinpoint your exact physical location and schedule.',
          suggestion: 'at the airport'
        },
        {
          id: 'specific_workplace_role', tier: 'moderate', label: 'Specific Role + Employer Stage',
          regex: /\b(?:as\s+(?:a|an|one\s+of\s+the\s+\d+)\s+(?:staff|principal|senior|lead|founding|chief)?\s*(?:engineer|designer|pm|product manager|attorney|lawyer|doctor|surgeon|analyst|researcher)\s+at\s+(?:a|an|my)\s+(?:series\s+[A-E]|seed|fortune\s+\d+|faang|yc|local)\s+[a-z\s]{3,30})\b/gi,
          explanation: 'Combining a narrow job title with company stage/industry significantly narrows down who you are.',
          suggestion: 'in my role'
        },
        {
          id: 'self_employer_or_school', tier: 'moderate', label: 'Employer or School Disclosure',
          regex: /\b(?:(?:i\s+)?work(?:ing)?\s+(?:at|for)|i'?m\s+working\s+(?:at|for)|my\s+job\s+at|i\s+go\s+to|(?:i\s+)?attend(?:ing)?|(?:i\s+)?study(?:ing)?\s+at|student\s+at)\s+(?:[a-z0-9][a-z0-9.&'-]{1,20}(?:\s+(?!and\b|but\b|where\b|with\b|so\b|because\b|right\b)[a-z0-9][a-z0-9.&'-]{1,20}){0,2})\b/gi,
          explanation: 'Naming your employer or school makes it much easier to link this account to your real identity.',
          suggestion: 'where I work/study'
        },
        {
          id: 'self_location', tier: 'moderate', label: 'Location / Country Disclosure',
          regex: /\b(?:(?:i\s+)?live\s+in|(?:i'?m\s+)?living\s+in|(?:i\s+)?moved\s+to|(?:i'?m\s+)?based\s+in|here\s+in|i'?m\s+from)\s+(?:[a-z][a-z.'-]{1,20}(?:\s+(?!and\b|but\b|where\b|with\b|so\b|because\b|right\b|seeing\b|watching\b)[a-z][a-z.'-]{1,20}){0,2})\b/gi,
          explanation: 'Disclosing your country, city, or neighborhood narrows down your geographic location.',
          suggestion: 'where I live'
        },
        {
          id: 'proximity_landmark', tier: 'moderate', label: 'Home/Work Proximity Landmark',
          regex: /\b(?:two|2|three|3|five|5|\d+)\s+(?:blocks|mins|minutes)\s+(?:from|away\s+from)\s+(?:my\s+(?:apartment|house|home|office|place|dorm|campus))\b/gi,
          explanation: 'Describing exact walking distance from your home or office lets people triangulate your neighborhood.',
          suggestion: 'near where I live'
        },
        {
          id: 'birthday_or_dob', tier: 'moderate', label: 'Birthday / Birth Year / Cohort',
          regex: /\b(?:(?:my\s+)?(?:birthday|bday|b-day|dob)\s+(?:is\s+)?(?:in\s+|on\s+)?(?:(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2}(?:st|nd|rd|th)?(?:,?\s+(?:19|20)\d{2})?|\d{1,2}\/\d{1,2}(?:\/(?:19|20)?\d{2})?|(?:19|20)\d{2})|born\s+(?:in|on)\s+(?:(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2}(?:,?\s+(?:19|20)\d{2})?|(?:19|20)\d{2})|class\s+of\s+(?:19|20)\d{2}|graduated\s+in\s+(?:19|20)\d{2})\b/gi,
          explanation: 'Exact birthday, birth year, or graduation cohort narrows your age and public record matches.',
          suggestion: 'a while back'
        },
        {
          id: 'exact_age', tier: 'moderate', label: 'Exact Age Disclosure',
          regex: /\b(?:(?:i'?m|i\s+am|turning)\s+(?:1[3-9]|[2-9]\d)\s*(?:years?\s+old|y\/o|yo)|turning\s+(?:1[3-9]|[2-9]\d))\b/gi,
          explanation: 'Sharing your exact age combines with other clues to narrow down who you are.',
          suggestion: 'my age'
        }
      ];

      function scanUrls(text) {
        const findings = [];
        const urlRegex = /\bhttps?:\/\/[^\s<>()]+/gi;
        let m;
        while ((m = urlRegex.exec(text)) !== null) {
          const rawUrl = m[0].replace(/[.,!?;:]+$/, '');
          const start = m.index, end = start + rawUrl.length;
          try {
            const parsed = new URL(rawUrl);
            const host = parsed.hostname.toLowerCase();
            if (PRIVATE_HOSTS.some(h => host === h || host.endsWith('.' + h))) {
              findings.push({
                id: `private_url_${start}_${end}`, tier: 'high', label: 'Identity-Linked URL',
                matchedText: rawUrl, start, end,
                explanation: `Links to ${host} frequently expose your real account name, profile, or organization.`,
                suggestion: '[REMOVED LINK]'
              });
              continue;
            }
            const leaky = [];
            const clean = new URL(rawUrl);
            for (const key of Array.from(parsed.searchParams.keys())) {
              if (TRACKING_PARAMS.has(key.toLowerCase())) {
                leaky.push(key);
                clean.searchParams.delete(key);
              }
            }
            if (leaky.length > 0) {
              findings.push({
                id: `tracking_url_${start}_${end}`, tier: 'moderate', label: 'Account-Tracking URL Parameters',
                matchedText: rawUrl, start, end,
                explanation: `Contains share-tracking parameters (${leaky.join(', ')}) that link viewers back to your account.`,
                suggestion: clean.toString()
              });
            }
          } catch (_) {}
        }
        return findings;
      }

      function scanText(text) {
        if (!text || !text.trim()) return [];
        const findings = [...scanUrls(text)];
        for (const rule of PATTERN_RULES) {
          rule.regex.lastIndex = 0;
          let m;
          while ((m = rule.regex.exec(text)) !== null) {
            const matched = m[0];
            if (rule.validate && !rule.validate(matched)) continue;
            findings.push({
              id: `${rule.id}_${m.index}_${m.index + matched.length}`,
              tier: rule.tier, label: rule.label, matchedText: matched,
              start: m.index, end: m.index + matched.length,
              explanation: rule.explanation, suggestion: rule.suggestion
            });
          }
        }
        const tierOrder = { high: 3, moderate: 2, low: 1 };
        findings.sort((a, b) => (a.start - b.start) || (tierOrder[b.tier] - tierOrder[a.tier]));
        const kept = [];
        for (const item of findings) {
          if (!kept.some(k => item.start < k.end && item.end > k.start)) kept.push(item);
        }
        return kept;
      }

      // === 2. PURE-BINARY FILE METADATA SANITIZER ===
      const LEAKY_FILENAMES = [
        { regex: /\b(?:20\d{2}[-_.]?(?:0[1-9]|1[0-2])[-_.]?(?:0[1-9]|[12]\d|3[01]))\b/, reason: 'Filename embeds an exact capture date/timestamp.' },
        { regex: /screenshot[\s_-]+20\d{2}/i, reason: 'OS screenshot filename leaks exact local capture timestamp and OS type.' },
        { regex: /^(?:IMG|PXL|DSC|VID|DCIM|MVIMG)[_-]\d{4,}/i, reason: 'Camera filename leaks phone/camera ecosystem and sequence number.' },
        { regex: /(?:resume|cv|tax|w2|invoice|passport|license|id_card|medical|ssn)/i, reason: 'Filename strongly suggests a sensitive personal document.' }
      ];

      function randomizeFilename(name) {
        const extMatch = name.match(/(\.[a-zA-Z0-9]{1,8})$/);
        const ext = extMatch ? extMatch[1].toLowerCase() : '.bin';
        const arr = new Uint8Array(5);
        crypto.getRandomValues(arr);
        const token = Array.from(arr, b => b.toString(16).padStart(2, '0')).join('');
        return `upload_${token}${ext}`;
      }

      function stripJpegMetadata(buffer) {
        const bytes = new Uint8Array(buffer);
        if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) return { bytes, stripped: false };
        const chunks = [bytes.slice(0, 2)];
        let offset = 2, stripped = false;
        while (offset < bytes.length - 1) {
          if (bytes[offset] !== 0xff) { chunks.push(bytes.slice(offset)); break; }
          const marker = bytes[offset + 1];
          if (marker === 0xda) { chunks.push(bytes.slice(offset)); break; }
          if (marker === 0xd9) { chunks.push(bytes.slice(offset, offset + 2)); break; }
          if ((marker >= 0xd0 && marker <= 0xd7) || marker === 0x01) {
            chunks.push(bytes.slice(offset, offset + 2)); offset += 2; continue;
          }
          if (offset + 4 > bytes.length) { chunks.push(bytes.slice(offset)); break; }
          const segLen = (bytes[offset + 2] << 8) | bytes[offset + 3];
          const total = 2 + segLen;
          if (marker === 0xe1 || marker === 0xec || marker === 0xed || marker === 0xee || marker === 0xfe) {
            stripped = true;
          } else {
            chunks.push(bytes.slice(offset, offset + total));
          }
          offset += total;
        }
        if (!stripped) return { bytes, stripped: false };
        const totalLen = chunks.reduce((s, c) => s + c.length, 0);
        const out = new Uint8Array(totalLen);
        let pos = 0;
        for (const c of chunks) { out.set(c, pos); pos += c.length; }
        return { bytes: out, stripped: true };
      }

      function stripPngMetadata(buffer) {
        const bytes = new Uint8Array(buffer);
        const sig = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
        if (bytes.length < 8 || !sig.every((v, i) => bytes[i] === v)) return { bytes, stripped: false };
        const stripTypes = new Set(['tEXt', 'zTXt', 'iTXt', 'eXIf', 'tIME']);
        const chunks = [bytes.slice(0, 8)];
        let offset = 8, stripped = false;
        while (offset + 12 <= bytes.length) {
          const view = new DataView(bytes.buffer, bytes.byteOffset + offset, 4);
          const dataLen = view.getUint32(0, false);
          const type = String.fromCharCode(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7]);
          const chunkTotal = 12 + dataLen;
          if (offset + chunkTotal > bytes.length) { chunks.push(bytes.slice(offset)); break; }
          if (stripTypes.has(type)) { stripped = true; } else { chunks.push(bytes.slice(offset, offset + chunkTotal)); }
          offset += chunkTotal;
          if (type === 'IEND') break;
        }
        if (!stripped) return { bytes, stripped: false };
        const totalLen = chunks.reduce((s, c) => s + c.length, 0);
        const out = new Uint8Array(totalLen);
        let pos = 0;
        for (const c of chunks) { out.set(c, pos); pos += c.length; }
        return { bytes: out, stripped: true };
      }

      async function inspectFile(file) {
        const findings = [];
        let sanitizedFile = file;
        let nextName = file.name;

        for (const pat of LEAKY_FILENAMES) {
          if (pat.regex.test(file.name)) {
            findings.push({ tier: 'moderate', label: 'Leaky Filename', matchedText: file.name, explanation: pat.reason });
            nextName = randomizeFilename(file.name);
            break;
          }
        }

        const lower = file.name.toLowerCase();
        const isJpeg = file.type === 'image/jpeg' || lower.endsWith('.jpg') || lower.endsWith('.jpeg');
        const isPng = file.type === 'image/png' || lower.endsWith('.png');
        if (isJpeg || isPng) {
          try {
            const buf = await file.arrayBuffer();
            const res = isJpeg ? stripJpegMetadata(buf) : stripPngMetadata(buf);
            if (res.stripped) {
              findings.push({
                tier: 'high', label: 'Embedded Image Metadata (EXIF / XMP)',
                matchedText: file.name,
                explanation: 'Image contains embedded EXIF/XMP metadata (which can include GPS coordinates, camera model, or capture timestamp).'
              });
              sanitizedFile = new File([res.bytes], nextName, { type: file.type, lastModified: Date.now() });
            } else if (nextName !== file.name) {
              sanitizedFile = new File([buf], nextName, { type: file.type, lastModified: Date.now() });
            }
          } catch (_) {}
        }
        return { originalFile: file, sanitizedFile, findings };
      }

      // === 3. SITE ADAPTERS & EDITABLE HELPERS ===
      const GENERIC_SUBMIT = /^(post|reply|send|submit|comment|publish|tweet|repost|share|save comment|add comment|create post)$/i;

      function isEditable(el) {
        if (!(el instanceof HTMLElement)) return false;
        if (el.closest('ren-shadowshield-root')) return false;
        if (el.closest('form')?.querySelector('input[type="password"]')) return false;
        const tag = el.tagName.toLowerCase();
        if (tag === 'textarea') return true;
        if (tag === 'input') return ['text', 'search', 'url'].includes((el.type || 'text').toLowerCase());
        return el.isContentEditable || el.getAttribute('contenteditable') === 'true' || el.getAttribute('role') === 'textbox';
      }

      function getEditableText(el) {
        if (el instanceof HTMLTextAreaElement || el instanceof HTMLInputElement) return el.value;
        return el.innerText ?? el.textContent ?? '';
      }

      function replaceTextInEditable(el, targetText, replacement) {
        if (el instanceof HTMLTextAreaElement || el instanceof HTMLInputElement) {
          const idx = el.value.indexOf(targetText);
          if (idx === -1) return false;
          const next = el.value.slice(0, idx) + replacement + el.value.slice(idx + targetText.length);
          const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
          if (setter) setter.call(el, next); else el.value = next;
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return true;
        }
        const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
        let node;
        while ((node = walker.nextNode())) {
          const text = node.nodeValue ?? '';
          const idx = text.indexOf(targetText);
          if (idx !== -1) {
            el.focus();
            const range = document.createRange();
            range.setStart(node, idx);
            range.setEnd(node, idx + targetText.length);
            const sel = window.getSelection();
            if (sel) { sel.removeAllRanges(); sel.addRange(range); }
            const ok = typeof document.execCommand === 'function' && document.execCommand('insertText', false, replacement);
            if (!ok) {
              node.nodeValue = text.slice(0, idx) + replacement + text.slice(idx + targetText.length);
              el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertReplacementText', data: replacement }));
            }
            return true;
          }
        }
        return false;
      }

      function isSubmitButton(target) {
        const btn = target.closest('button, [role="button"], input[type="submit"]');
        if (!btn || btn.closest('ren-shadowshield-root')) return false;
        if (btn.closest('form')?.querySelector('input[type="password"]')) return false;
        const testId = btn.getAttribute('data-testid') || '';
        if (testId === 'tweetButton' || testId === 'tweetButtonInline' || testId === 'dmComposerSendButton') return true;
        if (btn.closest('#submit-button, ytd-button-renderer#submit-button')) return true;
        if (btn.getAttribute('type') === 'submit') return true;
        const label = (btn.getAttribute('aria-label') || btn.textContent || '').trim();
        return GENERIC_SUBMIT.test(label);
      }

      function findNearestComposer(target) {
        const btn = target.closest('button, [role="button"], input[type="submit"]') || target;
        const form = btn.closest('form');
        if (form) {
          const ed = form.querySelector('textarea, [contenteditable="true"], [role="textbox"]');
          if (ed) return ed;
        }
        let container = btn.parentElement;
        for (let depth = 0; depth < 10 && container; depth++) {
          const eds = container.querySelectorAll('textarea, [contenteditable="true"], [role="textbox"]');
          if (eds.length > 0) {
            for (const ed of eds) { if (getEditableText(ed).trim().length > 0) return ed; }
            return eds[0];
          }
          container = container.parentElement;
        }
        return document.querySelector('[data-testid^="tweetTextarea_"][contenteditable="true"], [data-testid="dmComposerTextInput"]');
      }

      function submitsOnPlainEnter(composer) {
        const host = location.hostname.toLowerCase();
        if (host.endsWith('discord.com')) return true;
        if (composer.getAttribute('data-testid') === 'dmComposerTextInput') return true;
        return composer.tagName.toLowerCase() === 'input' || composer.getAttribute('data-enter-submit') === 'true';
      }

      // === 4. SHADOWSHIELD MODAL (ISOLATED SHADOW DOM, NO MASCOT) ===
      let activeModalHost = null;
      function closeModal() {
        if (activeModalHost) { activeModalHost.remove(); activeModalHost = null; }
      }

      function esc(str) {
        return String(str).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
      }

      function showTextModal(composer, findings, onReplay) {
        closeModal();
        const host = document.createElement('ren-shadowshield-root');
        const shadow = host.attachShadow({ mode: 'closed' });
        activeModalHost = host;

        const hasHigh = findings.some(f => f.tier === 'high');
        const itemsHtml = findings.map((f, i) => `
          <div class="item">
            <div class="item-head">
              <span class="badge ${f.tier}">${f.tier.toUpperCase()}</span>
              <span class="label">${esc(f.label)}</span>
              ${f.suggestion ? `<button class="mini-btn" data-redact="${i}">Redact</button>` : ''}
            </div>
            <div class="match">${esc(f.matchedText)}</div>
            <div class="desc">${esc(f.explanation)}</div>
          </div>
        `).join('');

        shadow.innerHTML = `
          <style>
            :host { all: initial; }
            .backdrop {
              position: fixed; inset: 0; z-index: 2147483647;
              background: rgba(6, 8, 15, 0.56); backdrop-filter: blur(10px); -webkit-backdrop-filter: blur(10px);
              display: flex; align-items: center; justify-content: center; padding: 20px;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
            }
            .card {
              width: min(460px, 100%); max-height: 82vh; overflow: hidden; display: flex; flex-direction: column;
              background: #1a140d; color: #f8fafc; border: 1.5px solid #f59e0b;
              border-radius: 18px; box-shadow: 0 24px 64px rgba(0,0,0,0.55);
            }
            .header {
              display: flex; align-items: center; gap: 10px; padding: 16px 18px 12px;
              border-bottom: 1px solid rgba(245, 158, 11, 0.22);
            }
            .icon { color: #f59e0b; width: 20px; height: 20px; flex-shrink: 0; }
            .title { font-size: 16px; font-weight: 700; letter-spacing: -0.01em; }
            .sub { font-size: 12px; color: #94a3b8; margin-top: 2px; }
            .list { padding: 12px 18px; overflow-y: auto; display: flex; flex-direction: column; gap: 10px; }
            .item {
              background: rgba(255,255,255,0.04); border: 1px solid rgba(255,255,255,0.09);
              border-radius: 12px; padding: 10px 12px;
            }
            .item-head { display: flex; align-items: center; gap: 8px; }
            .badge { font-size: 10px; font-weight: 700; padding: 2px 6px; border-radius: 999px; }
            .badge.high { background: rgba(244,63,94,0.22); color: #fda4af; border: 1px solid rgba(244,63,94,0.45); }
            .badge.moderate { background: rgba(245,158,11,0.22); color: #fcd34d; border: 1px solid rgba(245,158,11,0.45); }
            .label { font-size: 13px; font-weight: 600; flex: 1; }
            .match {
              margin-top: 6px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px;
              background: rgba(0,0,0,0.35); padding: 4px 8px; border-radius: 6px; color: #fde68a; word-break: break-all;
            }
            .desc { margin-top: 5px; font-size: 12px; color: #94a3b8; line-height: 1.4; }
            .mini-btn {
              background: rgba(245,158,11,0.18); color: #fcd34d; border: 1px solid rgba(245,158,11,0.4);
              border-radius: 7px; padding: 3px 8px; font-size: 11px; font-weight: 600; cursor: pointer;
            }
            .actions {
              display: flex; gap: 8px; justify-content: flex-end; padding: 12px 18px 16px;
              border-top: 1px solid rgba(255,255,255,0.08);
            }
            button.btn {
              border-radius: 10px; padding: 8px 14px; font-size: 13px; font-weight: 600; cursor: pointer; border: none;
            }
            .btn-primary { background: #f59e0b; color: #1a140d; }
            .btn-secondary { background: rgba(255,255,255,0.09); color: #e2e8f0; }
            .btn-ghost { background: transparent; color: #94a3b8; }
          </style>
          <div class="backdrop">
            <div class="card" role="dialog" aria-modal="true" aria-label="ShadowShield Leak Alert">
              <div class="header">
                <svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                  <path d="M17.94 17.94A10.07 10.07 0 0 1 12 20c-7 0-11-8-11-8a18.45 18.45 0 0 1 5.06-5.94"/>
                  <path d="M9.9 4.24A9.12 9.12 0 0 1 12 4c7 0 11 8 11 8a18.5 18.5 0 0 1-2.16 3.19"/>
                  <line x1="1" y1="1" x2="23" y2="23"/>
                </svg>
                <div>
                  <div class="title">ShadowShield</div>
                  <div class="sub">${hasHigh ? 'High-risk personal data detected before sending' : 'Potential identity clue detected before sending'}</div>
                </div>
              </div>
              <div class="list">${itemsHtml}</div>
              <div class="actions">
                <button class="btn btn-ghost" id="ss-cancel">Cancel</button>
                <button class="btn btn-secondary" id="ss-send">Send Anyway</button>
                <button class="btn btn-primary" id="ss-redact-all">Redact All &amp; Send</button>
              </div>
            </div>
          </div>
        `;

        shadow.querySelectorAll('[data-redact]').forEach(btn => {
          btn.addEventListener('click', () => {
            const f = findings[Number(btn.getAttribute('data-redact'))];
            if (f && f.suggestion) {
              replaceTextInEditable(composer, f.matchedText, f.suggestion);
              btn.textContent = 'Redacted';
              btn.disabled = true;
            }
          });
        });

        shadow.getElementById('ss-cancel').addEventListener('click', closeModal);
        shadow.querySelector('.backdrop').addEventListener('click', e => {
          if (e.target === e.currentTarget) closeModal();
        });
        shadow.getElementById('ss-send').addEventListener('click', () => {
          closeModal();
          onReplay();
        });
        shadow.getElementById('ss-redact-all').addEventListener('click', () => {
          for (const f of findings) {
            if (f.suggestion) replaceTextInEditable(composer, f.matchedText, f.suggestion);
          }
          closeModal();
          onReplay();
        });

        document.documentElement.appendChild(host);
      }

      function showUploadModal(results, onApprove) {
        closeModal();
        const host = document.createElement('ren-shadowshield-root');
        const shadow = host.attachShadow({ mode: 'closed' });
        activeModalHost = host;

        const itemsHtml = results.flatMap(r => r.findings).map(f => `
          <div class="item">
            <div class="item-head">
              <span class="badge ${f.tier}">${f.tier.toUpperCase()}</span>
              <span class="label">${esc(f.label)}</span>
            </div>
            <div class="match">${esc(f.matchedText)}</div>
            <div class="desc">${esc(f.explanation)}</div>
          </div>
        `).join('');

        shadow.innerHTML = `
          <style>
            :host { all: initial; }
            .backdrop {
              position: fixed; inset: 0; z-index: 2147483647;
              background: rgba(6, 8, 15, 0.56); backdrop-filter: blur(10px); -webkit-backdrop-filter: blur(10px);
              display: flex; align-items: center; justify-content: center; padding: 20px;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
            }
            .card {
              width: min(460px, 100%); max-height: 82vh; overflow: hidden; display: flex; flex-direction: column;
              background: #1a140d; color: #f8fafc; border: 1.5px solid #f59e0b;
              border-radius: 18px; box-shadow: 0 24px 64px rgba(0,0,0,0.55);
            }
            .header { display: flex; align-items: center; gap: 10px; padding: 16px 18px 12px; border-bottom: 1px solid rgba(245,158,11,0.22); }
            .icon { color: #f59e0b; width: 20px; height: 20px; flex-shrink: 0; }
            .title { font-size: 16px; font-weight: 700; }
            .sub { font-size: 12px; color: #94a3b8; margin-top: 2px; }
            .list { padding: 12px 18px; overflow-y: auto; display: flex; flex-direction: column; gap: 10px; }
            .item { background: rgba(255,255,255,0.04); border: 1px solid rgba(255,255,255,0.09); border-radius: 12px; padding: 10px 12px; }
            .item-head { display: flex; align-items: center; gap: 8px; }
            .badge { font-size: 10px; font-weight: 700; padding: 2px 6px; border-radius: 999px; }
            .badge.high { background: rgba(244,63,94,0.22); color: #fda4af; border: 1px solid rgba(244,63,94,0.45); }
            .badge.moderate { background: rgba(245,158,11,0.22); color: #fcd34d; border: 1px solid rgba(245,158,11,0.45); }
            .label { font-size: 13px; font-weight: 600; flex: 1; }
            .match { margin-top: 6px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; background: rgba(0,0,0,0.35); padding: 4px 8px; border-radius: 6px; color: #fde68a; }
            .desc { margin-top: 5px; font-size: 12px; color: #94a3b8; line-height: 1.4; }
            .actions { display: flex; gap: 8px; justify-content: flex-end; padding: 12px 18px 16px; border-top: 1px solid rgba(255,255,255,0.08); }
            button.btn { border-radius: 10px; padding: 8px 14px; font-size: 13px; font-weight: 600; cursor: pointer; border: none; }
            .btn-primary { background: #f59e0b; color: #1a140d; }
            .btn-secondary { background: rgba(255,255,255,0.09); color: #e2e8f0; }
            .btn-ghost { background: transparent; color: #94a3b8; }
          </style>
          <div class="backdrop">
            <div class="card" role="dialog" aria-modal="true" aria-label="ShadowShield File Check">
              <div class="header">
                <svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                  <path d="M17.94 17.94A10.07 10.07 0 0 1 12 20c-7 0-11-8-11-8a18.45 18.45 0 0 1 5.06-5.94"/>
                  <path d="M9.9 4.24A9.12 9.12 0 0 1 12 4c7 0 11 8 11 8a18.5 18.5 0 0 1-2.16 3.19"/>
                  <line x1="1" y1="1" x2="23" y2="23"/>
                </svg>
                <div>
                  <div class="title">ShadowShield</div>
                  <div class="sub">Hidden metadata or leaky filename detected in upload</div>
                </div>
              </div>
              <div class="list">${itemsHtml}</div>
              <div class="actions">
                <button class="btn btn-ghost" id="ss-cancel">Cancel</button>
                <button class="btn btn-secondary" id="ss-orig">Upload Original</button>
                <button class="btn btn-primary" id="ss-clean">Strip Metadata &amp; Upload</button>
              </div>
            </div>
          </div>
        `;

        shadow.getElementById('ss-cancel').addEventListener('click', closeModal);
        shadow.querySelector('.backdrop').addEventListener('click', e => {
          if (e.target === e.currentTarget) closeModal();
        });
        shadow.getElementById('ss-orig').addEventListener('click', () => {
          closeModal();
          onApprove(results.map(r => r.originalFile));
        });
        shadow.getElementById('ss-clean').addEventListener('click', () => {
          closeModal();
          onApprove(results.map(r => r.sanitizedFile));
        });

        document.documentElement.appendChild(host);
      }

      // === 5. UNIVERSAL CAPTURE-PHASE INTERCEPTOR ===
      let activeComposer = null;
      const bypassedEvents = new WeakSet();
      const bypassTargets = new WeakSet();

      window.addEventListener('focusin', e => {
        if (e.target instanceof HTMLElement && isEditable(e.target)) activeComposer = e.target;
      }, true);

      window.addEventListener('keydown', e => {
        if (e.key === 'Escape' && activeModalHost) { closeModal(); return; }
        if (bypassedEvents.has(e)) return;
        const target = e.target;
        if (!(target instanceof HTMLElement)) return;
        const composer = isEditable(target) ? target : target.closest('[contenteditable="true"], [role="textbox"], textarea');
        if (!composer || !isEditable(composer)) return;

        const isMetaEnter = e.key === 'Enter' && (e.metaKey || e.ctrlKey);
        const isPlainEnter = e.key === 'Enter' && !e.shiftKey && !e.altKey && !e.metaKey && !e.ctrlKey && submitsOnPlainEnter(composer);
        if (!isMetaEnter && !isPlainEnter) return;

        const findings = scanText(getEditableText(composer));
        if (findings.length === 0) return;

        e.preventDefault();
        e.stopImmediatePropagation();
        showTextModal(composer, findings, () => {
          const synthetic = new KeyboardEvent('keydown', {
            key: e.key, code: e.code, ctrlKey: e.ctrlKey, metaKey: e.metaKey, shiftKey: e.shiftKey,
            bubbles: true, cancelable: true
          });
          bypassedEvents.add(synthetic);
          composer.dispatchEvent(synthetic);
        });
      }, true);

      window.addEventListener('click', e => {
        if (bypassedEvents.has(e)) return;
        const target = e.target;
        if (!(target instanceof HTMLElement) || target.closest('ren-shadowshield-root')) return;
        const btn = target.closest('button, [role="button"], input[type="submit"]') || target;
        if (bypassTargets.has(btn)) { bypassTargets.delete(btn); return; }
        if (!isSubmitButton(target)) return;

        const composer = findNearestComposer(target) || activeComposer;
        if (!composer || !isEditable(composer)) return;
        const findings = scanText(getEditableText(composer));
        if (findings.length === 0) return;

        e.preventDefault();
        e.stopImmediatePropagation();
        showTextModal(composer, findings, () => {
          bypassTargets.add(btn);
          btn.click();
        });
      }, true);

      window.addEventListener('submit', e => {
        if (bypassedEvents.has(e)) return;
        const form = e.target;
        if (!(form instanceof HTMLFormElement)) return;
        if (bypassTargets.has(form)) { bypassTargets.delete(form); return; }
        if (form.querySelector('input[type="password"]')) return;

        const composer = form.querySelector('textarea, [contenteditable="true"], [role="textbox"]') || activeComposer;
        if (!composer || !isEditable(composer)) return;
        const findings = scanText(getEditableText(composer));
        if (findings.length === 0) return;

        e.preventDefault();
        e.stopImmediatePropagation();
        showTextModal(composer, findings, () => {
          bypassTargets.add(form);
          form.requestSubmit();
        });
      }, true);

      async function handleUploadFiles(files, replay) {
        const results = await Promise.all(files.map(inspectFile));
        const hasFindings = results.some(r => r.findings.length > 0);
        if (hasFindings) {
          showUploadModal(results, replay);
        } else {
          replay(results.map(r => r.sanitizedFile));
        }
      }

      window.addEventListener('change', e => {
        if (bypassedEvents.has(e)) return;
        const target = e.target;
        if (!(target instanceof HTMLInputElement) || target.type !== 'file' || !target.files || target.files.length === 0) return;
        const files = Array.from(target.files);
        e.preventDefault();
        e.stopImmediatePropagation();
        void handleUploadFiles(files, approved => {
          const dt = new DataTransfer();
          for (const f of approved) dt.items.add(f);
          target.files = dt.files;
          const synthetic = new Event('change', { bubbles: true });
          bypassedEvents.add(synthetic);
          target.dispatchEvent(synthetic);
        });
      }, true);

      window.addEventListener('drop', e => {
        if (bypassedEvents.has(e)) return;
        const target = e.target;
        if (!(target instanceof HTMLElement) || target.closest('ren-shadowshield-root')) return;
        const files = e.dataTransfer?.files ? Array.from(e.dataTransfer.files) : [];
        if (files.length === 0) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        void handleUploadFiles(files, approved => {
          const dt = new DataTransfer();
          for (const f of approved) dt.items.add(f);
          const synthetic = new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: dt });
          bypassedEvents.add(synthetic);
          target.dispatchEvent(synthetic);
        });
      }, true);

      window.addEventListener('paste', e => {
        if (bypassedEvents.has(e)) return;
        const target = e.target;
        if (!(target instanceof HTMLElement) || target.closest('ren-shadowshield-root')) return;
        const files = e.clipboardData?.files ? Array.from(e.clipboardData.files) : [];
        if (files.length === 0) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        void handleUploadFiles(files, approved => {
          const dt = new DataTransfer();
          for (const f of approved) dt.items.add(f);
          const synthetic = new ClipboardEvent('paste', { bubbles: true, cancelable: true, clipboardData: dt });
          bypassedEvents.add(synthetic);
          target.dispatchEvent(synthetic);
        });
      }, true);
    })();
    """#
}
