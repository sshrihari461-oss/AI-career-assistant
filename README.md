# 🎯 AI Career Assistant

A clean, modern, mobile-friendly web app for job seekers — powered by **Groq** (`openai/gpt-oss-120b`).

[![Deploy with Vercel](https://vercel.com/button)](https://vercel.com/new/clone?repository-url=https://github.com/sshrihari461-oss/AI-career-assistant)

---

## ✨ Features

| Tool | What it does |
|---|---|
| 🎯 **ATS Screener** | Paste a job description → get a match score out of 100, missing keywords, matched skills, and actionable next steps |
| ✍️ **Resume Improver** | Rewrites weak resume bullets with stronger action verbs + generates a tailored cover letter (copy or download as `.txt`) |
| 🎙️ **Mock Interview** | Generates interview questions from your resume, scores each answer out of 10 with rubric breakdown and sample strong responses |

---

## 🔒 Privacy & Zero-Storage Design

- **In-memory only** — PDF/TXT resumes are parsed locally in the browser using PDF.js and held in JavaScript session memory
- **Never stored** — no `localStorage`, no `sessionStorage`, no database, no server disk writes
- **API key stays server-side** — your `GROQ_API_KEY` lives in `.env` and is never exposed to the browser

---

## 🚀 Running Locally (Windows)

### Prerequisites
- Windows 10/11 with PowerShell 5.1+
- A free [Groq API key](https://console.groq.com)

### Steps

1. **Clone the repo**
   ```
   git clone https://github.com/sshrihari461-oss/AI-career-assistant.git
   cd AI-career-assistant
   ```

2. **Add your API key**
   ```
   copy .env.example .env
   ```
   Then open `.env` and replace `gsk_your_groq_api_key_here` with your real key.

3. **Start the server**
   
   Double-click `start.bat`  —  or run in PowerShell:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\server.ps1
   ```

4. **Open in browser**
   
   → **http://localhost:8080**

---

## 📁 Project Structure

```
AI-career-assistant/
├── server.ps1          # PowerShell HTTP server + Groq API proxy
├── start.bat           # One-click launcher (Windows)
├── .env.example        # API key template (copy → .env)
├── .gitignore          # Keeps .env out of version control
├── README.md
└── public/
    ├── index.html      # App shell & markup
    ├── styles.css      # Dark/light glassmorphic design system
    └── app.js          # In-memory PDF parsing, Groq calls, all tool logic
```

---

## 🛠️ Tech Stack

- **Frontend** — Vanilla JS (ES2022), HTML5, CSS3 (glassmorphism, CSS custom properties)
- **PDF Parsing** — [PDF.js](https://mozilla.github.io/pdf.js/) v3.11 (browser-side, no server upload)
- **AI** — [Groq API](https://console.groq.com) · `openai/gpt-oss-120b` reasoning model
- **Server** — PowerShell 5.1 `TcpListener` (zero Node.js / Python dependency on Windows)

---

## ⚙️ Environment Variables

| Variable | Description |
|---|---|
| `GROQ_API_KEY` | Your Groq API key from [console.groq.com](https://console.groq.com) |
| `PORT` | Server port (default: `8080`) |

---

## 📄 License

MIT
