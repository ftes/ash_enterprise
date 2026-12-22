import { Link } from 'router';
import { useTranslation } from 'i18n';

export function Nav() {
  const { t } = useTranslation();
  return (
    <nav>
      <a href="/items" aria-label={t('NAV.ITEMS')}>icon</a>
      <a href="/widgets">{t('NAV.WIDGETS')}</a>
      <a href="/help">Help</a>
    </nav>
  );
}
