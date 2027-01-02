import { Navigate } from 'react-router-dom';
import { useAuth } from '../context/AuthContext';
import AdminLayout from './AdminLayout';

// Old /staff/... addresses: restaurant staff are sent to their restaurant's dashboard; the platform admin keeps the all-restaurants view.
export default function StaffEntry({ to, children }) {
  const { role } = useAuth();
  if (role === 'staff') return <Navigate to={to} replace />;
  return role === 'admin' ? <AdminLayout>{children}</AdminLayout> : children;
}
