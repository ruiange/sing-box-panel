import {
  CloseCircleFilled, CloudServerOutlined, EyeInvisibleOutlined, EyeOutlined, LoadingOutlined, LockOutlined, UserOutlined,
} from '@ant-design/icons'
import { useRef, useState, type FormEvent } from 'react'
import '../style.css'

interface PanelLoginProps {
  siteTitle: string
  checking: boolean
  error: string
  onLogin: (password: string) => Promise<boolean>
}

export function PanelBrand() {
  return <span className="panel-brand" aria-hidden="true"><CloudServerOutlined /></span>
}

export default function PanelLogin({ siteTitle, checking, error, onLogin }: PanelLoginProps) {
  const username = useRef<HTMLInputElement>(null)
  const password = useRef<HTMLInputElement>(null)
  const [visible, setVisible] = useState(false)
  const [submitting, setSubmitting] = useState(false)
  const [accountError, setAccountError] = useState('')
  const [passwordError, setPasswordError] = useState('')

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (submitting) return
    // Read the actual inputs so browser and password-manager autofill work.
    const account = username.current?.value
    const secret = password.current?.value
    setAccountError(!account ? '请输入管理员账号' : account !== 'root' ? '管理员账号为 root' : '')
    setPasswordError(secret ? '' : '请输入管理员密码')
    if (account !== 'root' || !secret) {
      const invalid = account !== 'root' ? username : password
      invalid.current?.focus()
      return
    }
    setSubmitting(true)
    try {
      await onLogin(secret)
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <main className="panel-login" aria-label="管理员登录">
      <header className="panel-login-header">
        <PanelBrand />
        <h1>{siteTitle}</h1>
      </header>
      <p className="panel-login-description">管理员登录</p>
      {checking ? (
        <div className="panel-login-pending" role="status"><LoadingOutlined />正在连接面板…</div>
      ) : (
        <form name="admin-login" method="post" noValidate onSubmit={submit}>
          {error && <div className="panel-login-error" role="alert">{error}</div>}
          <label htmlFor="admin-login_username">管理员账号</label>
          <div className="panel-login-field">
            <UserOutlined aria-hidden="true" />
            <input id="admin-login_username" ref={username} defaultValue="root" name="username" required
              autoComplete="username" autoCapitalize="none" spellCheck={false} placeholder="请输入"
              aria-invalid={!!accountError} onInput={() => setAccountError('')} />
            <button className="panel-login-clear" type="button" aria-label="清空管理员账号" onClick={() => {
              if (username.current) {
                username.current.value = ''
                username.current.focus()
                setAccountError('')
              }
            }}><CloseCircleFilled /></button>
          </div>
          {accountError && <div role="alert">{accountError}</div>}
          <label htmlFor="admin-login_password">管理员密码</label>
          <div className="panel-login-field">
            <LockOutlined aria-hidden="true" />
            <input id="admin-login_password" ref={password} name="password" autoComplete="current-password"
              type={visible ? 'text' : 'password'} required placeholder="请输入"
              aria-invalid={!!passwordError} onInput={() => setPasswordError('')} />
            <button type="button" aria-label={visible ? '隐藏密码' : '显示密码'} onClick={() => setVisible(!visible)}>
              {visible ? <EyeOutlined /> : <EyeInvisibleOutlined />}
            </button>
          </div>
          {passwordError && <div role="alert">{passwordError}</div>}
          <button className="panel-login-submit" type="submit" disabled={submitting}>
            {submitting && <LoadingOutlined />}登录
          </button>
        </form>
      )}
    </main>
  )
}
