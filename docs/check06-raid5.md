# Check 6 · RAID-5 por software

## Datos

| Dato | Valor |
|---|---|
| Servidor | `mongo1` (EC2, Ubuntu 24.04, IP privada `172.31.16.195`) |
| Array | `/dev/md0`, nivel 5, 3 volúmenes EBS |
| Montaje | `/data` (ext4) |
| Uso | Datos de MongoDB del nodo `mongo1` (`/data/mongodb`) |

## Montaje

> Los nombres de los discos (`/dev/nvme1n1`…) dependen de la instancia; compruébalos
> con `lsblk` antes de lanzar nada.

```bash
lsblk                                   # ver los 3 volúmenes EBS vacíos
sudo apt install -y mdadm
sudo mdadm --create /dev/md0 --level=5 --raid-devices=3 \
  /dev/nvme1n1 /dev/nvme2n1 /dev/nvme3n1
cat /proc/mdstat                        # esperar a que termine la sincronización
sudo mkfs.ext4 /dev/md0
sudo mkdir -p /data
sudo mount /dev/md0 /data
```

Que sobreviva a un reinicio:

```bash
sudo mdadm --detail --scan | sudo tee -a /etc/mdadm/mdadm.conf
sudo update-initramfs -u
echo "UUID=$(sudo blkid -s UUID -o value /dev/md0) /data ext4 defaults,nofail 0 2" | sudo tee -a /etc/fstab
```

## Comprobación y prueba de fallo

```bash
cat /proc/mdstat
sudo mdadm --detail /dev/md0            # State: clean, 3 Active Devices
df -h /data
```

Simular la caída de un disco y reconstruir:

```bash
sudo mdadm /dev/md0 --fail /dev/nvme3n1
sudo mdadm --detail /dev/md0            # State: clean, degraded (los datos siguen)
sudo mdadm /dev/md0 --remove /dev/nvme3n1
sudo mdadm /dev/md0 --add /dev/nvme3n1
watch cat /proc/mdstat                  # recovery hasta volver a [UUU]
```

## Relación con otros checks

El `mongo-cluster.sh` del [check 17](check17-mongodb.md) detecta que `/data` está
montado y guarda allí los datos de MongoDB de `mongo1`.
