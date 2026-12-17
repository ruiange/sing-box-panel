import { App as AntApp, ConfigProvider, type ThemeConfig } from 'antd'
import zhCN from 'antd/locale/zh_CN'
import App from './App'
import type { PanelSession } from './usePanelSession'
import 'antd/dist/reset.css'
import './style.css'

const theme: ThemeConfig = {
  token: {
    colorPrimary: '#145abb',
    colorText: '#172740',
    colorTextSecondary: '#52647e',
    colorBgLayout: '#f2f5fa',
    borderRadius: 8,
    fontFamily: '"PingFang SC", "Microsoft YaHei", "Noto Sans CJK SC", sans-serif',
  },
  components: {
    Card: { headerHeight: 54 },
    Table: { headerBg: '#f5f8fc', headerColor: '#425671', rowHoverBg: '#f3f8ff' },
  },
}

export default function DesktopPanel({ session }: { session: PanelSession }) {
  return (
    <ConfigProvider locale={zhCN} theme={theme}>
      <AntApp><App session={session} /></AntApp>
    </ConfigProvider>
  )
}
